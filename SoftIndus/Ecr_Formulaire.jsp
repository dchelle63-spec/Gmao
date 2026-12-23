<%@ page language="java" contentType="text/html; charset=UTF-8" pageEncoding="UTF-8" trimDirectiveWhitespaces="true" buffer="32kb" import="SoftIndus.*" import="java.io.*" import="javax.json.*" import="java.sql.*" import="java.text.*" import="java.util.*" import="java.util.logging.*" import="javax.servlet.http.*" %>
<% /* ============================================================
     Ecr_Formulaire.jsp  (version refactorée + filtres popover + vue étiquettes + édition en ligne)
     - Helpers + classes métier en tête : esc, sqlLit, Colonne, Fk
     - Sécurité : identifiants validés, quotes échappées, échappement HTML (XSS)
     - Robustesse : IS_NULLABLE correct, parseInt sûr, try-with-resources
     - Performance : styles de libellés chargés en 1 requête, rs.last() (ResultSet plafonné par FETCH FIRST)
     - Filtres colonne par colonne, exécutés en PostgreSQL (buildFilterCond + sqlCond),
       interface "popover" (icône dans l'en-tête) => aucun élargissement des colonnes.
     - Vue "étiquettes" (cartes) en complément du tableau.
     - Édition en ligne (inline edit) des colonnes déclarées dans
       adx_objetsql.osql_chpseditable ("col1;col2", "col1,col2", [col1,col2], ["col1","col2"]).
       - Clic sur une cellule éditable => select (FK / booléen) ou input texte.
       - Sauvegarde par Trt_UpdateCell.jsp (colonne + PK validées côté serveur).
       - Options d'édition pré-calculées UNE fois par colonne (editOptionsMap) :
         aucun appel SQL dans les boucles de rendu.
     - Ordre des colonnes personnalisable : glisser-déposer directement dans le
       popover "Champs disponibles" (Ecr_TbleDisp.jsp) ; persiste dans
       adx_tbleDisp.disp_url (token #ord:) ; lecture des données par Colonne.idx
       (position physique dans le ResultSet), indépendante de l ordre d affichage.
     - Écran d'attente (spinner) affiché immédiatement après <body>
       (flush forcé) et masqué en fin de rendu.
     ============================================================*/
%>

<%!
    /*====================================================================================================================================================================================
    =================================================================================== Helpers ===================================================================================
    ======================================================================================================================================================================================*/

	public static boolean colonneExiste(DatabaseMetaData metadata,String catalog,String schema,String table,String colonne) throws SQLException
	{
		try (ResultSet rs = metadata.getColumns(catalog, schema, table, null))
		{
			while (rs.next())
			{
				if (colonne.equals(rs.getString("COLUMN_NAME"))) return true;
			}
		}
		return false;
	}

    public static int parseIntSafe(String s, int def)	// robustesse request.getParameter()
    {
        if (s == null || s.trim().isEmpty()) return def;
        try { return Integer.parseInt(s.trim()); } catch (NumberFormatException e) { return def; }
    }

    public static void logErr(Throwable t)
    {
        Logger.getLogger("Ecr_Formulaire").log(Level.SEVERE, "Ecr_Formulaire", t);
    }

    /* Construit la condition SQL d un filtre utilisateur sur une colonne. Retourne null si la valeur est refusée (sécurité). Fonctionnalités conservées : is null / is not null / like / ilike / in(...) / joker   */
    public static String buildFilterCond(String table, String col, String colType, String val)
    {
        String v = val.trim();
        if (v.isEmpty()) return null;
        if (v.contains(";") || v.contains("--") || v.toLowerCase().contains("union")) return null;  // Rejets de sécurité : tentative d injection multi-requêtes ou commentaire SQL

        String low = v.toLowerCase().replaceAll("\\s+", " ");
        boolean permissif = low.equals("is null") || low.equals("is not null") || low.startsWith("like ") || low.startsWith("ilike ") || low.startsWith("in (");
        if (permissif)  return table + "." + col + " " + outilsSql.escapeSql(v.replace("*","%"));
        int len = v.length() - 1;
        if (v.lastIndexOf("*") == len || v.indexOf("*") == 0)  return table + "." + col + " ilike '" + outilsSql.escapeSql(v.replace("*","%")) + "'";
        if ("timestamp".equals(colType))  return "cast(" + table + "." + col + " as date) = '" + outilsSql.escapeSql(v) + "'";
        if ("bool".equals(colType))
        {
            if (v.equals("t") || v.equals("f")) return table + "." + col + " = '" + outilsSql.escapeSql(v) + "'";
            if (v.equals("all")) return "1=1";
            return null;
        }
		
		// dans buildFilterCond, avant le return final " = '...' " :
		if (colType.indexOf("numeric") == 0 || colType.indexOf("int") == 0 || colType.indexOf("float") == 0 || colType.indexOf("real") == 0 || colType.indexOf("double") == 0)
		{
			String vNum = v.replace(" ", "").replace(',', '.');
			try { Double.parseDouble(vNum); }
			catch (NumberFormatException e) { return null; }   // valeur non numérique => filtre ignoré
			return table + "." + col + " = '" + outilsSql.escapeSql(vNum) + "'";
		}
		
        return table + "." + col + " = '" + outilsSql.escapeSql(v) + "'";
    }

     /* ==================================================================================================================================================================================
       Contrôles de filtre (popover par colonne)
       ================================================================================================================================================================================== */

    /** Valeurs (clé, libellé texte) d'une table mère pour le filtre FK, plafonnées à `limite`.
    Libellé = premier *_lib hors *_libhtml (les _libhtml contiennent du HTML, inutilisables en option).Identifiants quotés ; clés vides éliminées en SQL (le plafonnement reste donc exact). */    
    private static List<String[]> fkFilterValues(Colonne c, Connection con, int limite)
    {
        List<String[]> vals = new ArrayList<String[]>();
        boolean hasLib = c.hasFkLibTxt();
        String colCle = "\"" + c.fk.pkColumn + "\"";
        String sql = "select " + colCle + (hasLib ? ", \"" + c.fk.libTxt + "\"" : "") +
                     " from \"" + c.fk.pkSchema + "\".\"" + c.fk.pkTable + "\" where " + colCle + " is not null and length(trim(" + colCle + "::text)) > 0" +
                     (hasLib ? " order by 2, 1" : " order by 1") +  " limit " + limite;
        try (Statement st = con.createStatement(); ResultSet rs = st.executeQuery(sql))
        {
            while (rs.next())
            {
                String key = rs.getString(1).trim();
                String lib = hasLib ? rs.getString(2) : key;
                if (lib == null || lib.trim().isEmpty()) lib = key;
                lib = outilsDivers.escapeHtml(lib.trim());
                if (lib.length() > 40) lib = lib.substring(0, 40);
                vals.add(new String[]{ outilsDivers.escapeHtml(key), lib });
            }
        }
        catch (Exception e)
        {
            logErr(e);
            // Diagnostic visible temporairement dans le popover (à retirer ensuite)
            vals.add(new String[]{ "!!ERR", outilsDivers.escapeHtml(e.getMessage()) });
        }
        return vals;
    }

    /* ==================================================================================
       Édition en ligne (inline edit)
       ================================================================================== */

    /** Options <option> du select d'édition en ligne d'une colonne. 
    Booléen : Vrai/Faux. Clé étrangère : valeurs de la table mère (réutilise fkFilterValues, plafonné à 50).
    Chaîne vide (ou null) => la cellule s'éditera en input texte libre. */
    public static String buildEditOptions(Colonne c, Connection con)
    {
        try
        {
            StringBuilder sb = new StringBuilder();
            if (c.isBool())
            {
                sb.append("<option value=\"t\">Vrai</option>");
                sb.append("<option value=\"f\">Faux</option>");
            }
            else if (c.hasFk())
            {
                for (String[] kv : fkFilterValues(c, con, 50))
                {
                    if ("!!ERR".equals(kv[0])) continue;   // pas d'option de diagnostic dans l'édition
                    sb.append("<option value=\"").append(kv[0]).append("\">").append(kv[1]).append("</option>");
                }
            }
            return sb.toString();
        }
        catch (Exception e) { logErr(e); return ""; }
    }

    /** Attributs HTML de la cellule éditable : classe, colonne, clé primaire, options, handler de clic.
    Tout est échappé (attribut data-options = HTML d'options, double-échappé volontairement car relu via dataset). */    
    public static String buildEditAttr(Colonne c, String editOptions, String urlParam, String rawValue)
    {
        return " class=\"cellEdit\""
             + " data-col=\"" + outilsDivers.escapeHtml(c.name) + "\""
             + " data-pk=\"" + outilsDivers.escapeHtml(urlParam == null ? "" : urlParam) + "\""
             + " data-raw=\"" + outilsDivers.escapeHtml(rawValue == null ? "" : rawValue) + "\""
             + " data-null=\"" + (rawValue == null ? "true" : "false") + "\""
             + " data-nullable=\"" + (c.nullable ? "true" : "false") + "\""
             + ((editOptions != null && !editOptions.isEmpty()) ? " data-options=\"" + outilsDivers.escapeHtml(editOptions) + "\"" : "")
             + " onclick=\"editCell(this)\" title=\"Clic pour modifier\"";
    }
    /*====================================================================================================================================================================================
    =================================================================================== Classes métier ===================================================================================
    ======================================================================================================================================================================================*/

    /** Descriptif d'une clé étrangère (remplace le String[10] indexé à la main). */
    public static class Fk
    {
        String pkTable, pkSchema, pkColumn;   // côté table mère
        String fkColumn;                      // colonne locale
        String pkName, fkName;                // noms des contraintes
        String lib;                           // colonne libellé de la table mère (*_libhtml prioritaire)
        String libTxt;                        // colonne libellé TEXTE de la table mère
        boolean cleMultiple;                  // fait partie d'une clé multiple
        String fkColumnStyle;				  // Nom de la colonne de la table <=> Style Css de la valeur
        String fkStyle;						  // Nom de la colonne de la table <=> Style Css de la valeur
        boolean hasLib() { return outilsDivers.notEmpty(lib); }
        boolean hasStyle() { return outilsDivers.notEmpty(fkColumnStyle); }
    }

    /** Descriptif d'une colonne de la table affichée. */
    public static class Colonne
    {
        String  name, type, comment, style;
        int     size;
        int     idx;                    // position 1-based dans le ResultSet ("select table.*" = ordre physique) ; indépendante de l'ordre d affichage
        boolean nullable, pk, autoIncrement;
        String  defaut;                 // valeur par défaut Bdd
        boolean disp = true;           // affichée ?
        Fk      fk;                     // non null si clé étrangère

        boolean hasFk()         { return fk != null && outilsDivers.notEmpty(fk.pkTable); }
        boolean hasFkLib()      { return fk != null && fk.hasLib(); }
        boolean hasFkLibTxt()   { return fk != null && outilsDivers.notEmpty(fk.libTxt); }
        boolean hasFkStyle()    { return fk != null && fk.hasStyle(); }
        boolean isBool()        { return type.equals("bool") || type.equals("bit"); }
        boolean isDateHeure()   { return type.equals("date") || type.equals("timestamp") || type.equals("time"); }
        boolean isHtmlLib()     { return name.indexOf("_libhtml") >= 0 || (comment != null && comment.startsWith("Html")); }
        boolean isChampHtml()   { return name.indexOf("_html_") >= 0; }
        boolean isChemin()      { return name.indexOf("_chemin") >= 0 || (comment != null && comment.startsWith("Chemin ")); }
        boolean isLienFichier() { return name.indexOf("chem") >= 0 && type.equals("varchar") && size >= 200; }
    }

    /* ==================== Rendu HTML ==================== */

    /** Libellé d'un type fichier => image (colonnes "chemin"). */
    public static String imgFichier(String cellVal)
    {
        String low = cellVal.toLowerCase();
        if (low.indexOf(".pdf") >= 0) return "<img src=\"../Img/pdf-24.png\" data-tooltipright=\"" + outilsDivers.escapeHtml(cellVal) + "\"/>";
        if (low.indexOf(".csv") >= 0) return "<img src=\"../Img/csv-30.png\" data-tooltipright=\"" + outilsDivers.escapeHtml(cellVal) + "\"/>";
        if (low.indexOf(".") >= 0)   return "<img src=\"../Img/document-24.png\" data-tooltipright=\"" + outilsDivers.escapeHtml(cellVal) + "\"/>";
        return "<img src=\"../Img/dossier-24.png\" data-tooltipright=\"" + outilsDivers.escapeHtml(cellVal) + "\"/>";
    }

    /** Contexte de rendu passé en un seul paramètre aux helpers.*/
    public static class RenduCtx
    {
        public final SimpleDateFormat s1;   // dd/MM/yy HH:mm:ss
        public final SimpleDateFormat s2;   // dd/MM/yy
        public final SimpleDateFormat s1a;  // yyyy-MM-dd HH:mm:ss (tri)
        public final SimpleDateFormat s2a;  // yyyy-MM-dd (tri)
        public final SimpleDateFormat shm;  // HH:mm
        public final DecimalFormat df;      // nombres
        public RenduCtx(SimpleDateFormat s1, SimpleDateFormat s2, SimpleDateFormat s1a, SimpleDateFormat s2a, SimpleDateFormat shm, DecimalFormat df)
        { this.s1 = s1; this.s2 = s2; this.s1a = s1a; this.s2a = s2a; this.shm = shm; this.df = df; }
    }

    /** Formatage d'une valeur selon le type de colonne (rendu principal). */    
    public static String renderValeur(Colonne c, ResultSet rs, int idx, RenduCtx ctx) throws SQLException
    {
        SimpleDateFormat s1 = ctx.s1, s2 = ctx.s2, shm = ctx.shm; DecimalFormat df = ctx.df;
        if (c.isChampHtml())         			return "<img src=\"../Img/b_search.png\"/>";
        if (c.isBool())              			return "<input type=\"checkbox\"" + (("1".equals(rs.getString(idx)) || "t".equals(rs.getString(idx))) ? " checked" : "")  + " class=\"checkBoxDisabled\" readonly=\"readonly\"/>";
        if (c.type.equals("date"))        		return outilsDivers.escapeHtml(s2.format(rs.getDate(idx)));
        else if (c.type.equals("timestamp")) 	return outilsDivers.escapeHtml(s1.format(rs.getTimestamp(idx)));
        else if (c.type.equals("time"))       	return outilsDivers.escapeHtml(shm.format(rs.getTime(idx)));
        else if (c.type.indexOf("numeric") == 0) 	return outilsDivers.escapeHtml(df.format(rs.getDouble(idx)));
        else if (c.type.equals("varchar"))
        {
            if (c.isChemin()) return imgFichier(rs.getString(idx));
            String v = rs.getString(idx);
            return c.isHtmlLib() ? v : outilsDivers.escapeHtml(v);   // *_libhtml : HTML rendu tel quel
        }
        else if (c.type.equals("bytea")) return "";
        String v = rs.getString(idx);
        return c.isHtmlLib() ? v : outilsDivers.escapeHtml(v);
    }

    /** Cellule <td> complète : liens FK/chemin/html, valeur formatée, libellé FK complémentaire. Si `editable`, la cellule porte class="cellEdit" + data-col/data-pk/data-options + onclick="editCell(this)". */    
    public static String displayCell(Colonne c, ResultSet rs, int idx, boolean perime, RenduCtx ctx, boolean editable, String editOptions, String urlParam) throws SQLException
    {
        SimpleDateFormat s1 = ctx.s1, s2 = ctx.s2, s1a = ctx.s1a, s2a = ctx.s2a, shm = ctx.shm; DecimalFormat df = ctx.df;
        String cellVal = rs.getString(idx);
		String editAttr = editable ? buildEditAttr(c, editOptions, urlParam, cellVal) : "";
        if (cellVal == null)
        {
            // valeur null => cellule éditable quand même (affichage vide), sinon rendu historique
            if (editable) return "<td" + editAttr + "><p class=\"pStyleCol\">&nbsp;</p></td>";
            return "<td></td>";
        }
        StringBuilder td = new StringBuilder();

        // 1. Détermination du style de la balise TD (+ attributs d'édition en ligne)
        boolean isLongText = cellVal.length() >= 50;
        boolean isNotPathOrHtml = c.name.indexOf("chem") < 0 && !c.isChemin() && !c.isChampHtml();
        td.append("<td").append(editAttr);
        if (isLongText && isNotPathOrHtml)  td.append(" style=\"min-width:350px;max-width:400px;word-break:break-word;\">");
        else if (c.hasFkStyle())
        {
            String fkStyleVal = rs.getString(c.fk.fkColumn + "Style");
            if (fkStyleVal != null && !fkStyleVal.isEmpty())  td.append(" style=\"").append(outilsDivers.escapeHtml(fkStyleVal)).append("\">"); else td.append(">");
        }
        else  td.append(">");

        // 2. Div cachée : valeur brute triable (dates / booléens)
        if (c.isDateHeure() || c.isBool())
        {
            td.append("<div style=\"display:none\">");
            if ("date".equals(c.type)) { td.append(outilsDivers.escapeHtml(s2a.format(rs.getDate(idx)))); }
            else if ("timestamp".equals(c.type)) { td.append(outilsDivers.escapeHtml(s1a.format(rs.getTimestamp(idx)))); }
            else { td.append(outilsDivers.escapeHtml(cellVal)); }
            td.append("</div>");
        }

        // 3. Style de police partagé (basé sur la taille de la colonne)
        String fontSizeStyle = c.size >= 100 ? " style=\"font-size:12px;\"" : "";
        td.append("<p class=\"pStyleCol\"").append(fontSizeStyle).append(">");

        // Encodage de la valeur de cellule pour les URLs
        String encodedCellVal = outilsDivers.escapeJs(cellVal);

        // 4. Ouverture des liens éventuels (désactivés sur une cellule éditable : le clic sert à l'édition)
        if (c.hasFk() && !editable)
        {
            td.append("<a style=\"cursor:pointer;\"")
              .append(" onMouseOver=\"timer1=setTimeout(function(){openWindow(event,'detailChamps','Ecr_DetailForeignKey.jsp','&nomTable=").append(outilsDivers.escapeHtml(c.fk.pkTable))
              .append("&nomChamps=").append(outilsDivers.escapeHtml(c.fk.pkColumn))
              .append("&valChamps=").append(encodedCellVal).append("');},600)\"")
              .append(" onMouseOut=\"clearTimeout(timer1);clearWindow('detailChamps')\"")
              .append("    onclick=\"FormulaireSaisie('nomTable=").append(outilsDivers.escapeHtml(c.fk.pkTable))
              .append("&action=update&popup=2&").append(outilsDivers.escapeHtml(c.fk.pkColumn)).append("=").append(encodedCellVal).append("')\">");
        }

        if (c.isLienFichier() && !editable)  td.append("<a target=\"_blank\" data-tooltipright=\"").append(outilsDivers.escapeHtml(cellVal)).append("\" href=\"").append(outilsDivers.escapeHtml(cellVal)).append("\">");

        if (c.isChampHtml() && !editable)
        {
            String encodedHtmlVal = outilsDivers.percentEncode(cellVal.replace("\r", "").replace("\n", ""));
            td.append("<a style=\"cursor:pointer;\" ")
            .append("onclick=\"displayHtml(event,'detailHtml','")
            .append(encodedHtmlVal)
            .append("')\">");
        }

        // 5. Rendu de la valeur principale
        String cssClass = c.pk ? (perime ? "pStylePkPerime" : "pStylePk") : "pStyleCol";
        td.append("<font class=\"").append(cssClass).append("\"").append(fontSizeStyle).append("> ");
        try {  td.append(renderValeur(c, rs, idx, ctx));  } catch (Exception er) { logErr(er); td.append("err!"); }
        td.append("</font>");

        // 6. Fermetures des liens + outils FK
        if (c.hasFk() && !editable)
        {
            td.append("</a>");
            if (!c.fk.cleMultiple)
            {
                td.append("<a style=\"cursor:pointer;\" onclick=\"javascript:EcrUtilisation('nomTable=").append(outilsDivers.escapeHtml(c.fk.pkTable))
                  .append("&").append(outilsDivers.escapeHtml(c.fk.pkColumn)).append("=").append(encodedCellVal).append("')\">")
                  .append("<img src=\"../Img/b_search.png\" border=\"0\" width=\"10\"/></a>");
            }
        }

        if (c.isChampHtml() && !editable)  td.append("</a>");
        if (c.isLienFichier() && !editable)   td.append("</a>");

        // 7. Libellé complémentaire de la clé étrangère
        if (c.hasFkLib())
        {
            String fkLibVal = rs.getString(c.fk.fkColumn + "Compl");
            if (fkLibVal == null) fkLibVal = "";
            boolean isHtmlLib = c.fk.lib.indexOf("_libhtml") >= 0;
            String finalLib = isHtmlLib ? fkLibVal : outilsDivers.escapeHtml(fkLibVal);
            td.append("<span class=\"fkComplSep\" style=\"display:block;height:0\"></span><font class=\"pStyleFk\">").append(finalLib).append("</font>");
        }
        td.append("</p></td>");
        return td.toString();
    }

    /** Pour une valeur de cellule, réutilise displayCell et retire les balises <td>...</td> englobantes (utilisé par les cartes). */    
    public static String cellContenu(Colonne c, ResultSet rs, int idx, boolean perime, RenduCtx ctx, boolean editable, String editOptions, String urlParam) throws SQLException
    {
        String cell = displayCell(c, rs, idx, perime, ctx, editable, editOptions, urlParam);
        if (cell.equals("<td></td>")) return "";
        int deb = cell.indexOf('>') + 1;             // saute la balise <td ...> ouvrante (les attributs ne contiennent pas de '>')
        int fin = cell.lastIndexOf("</td>");
        if (deb < 0 || fin < deb) return "";
        return cell.substring(deb, fin);
    }
    /** Nom de colonne se terminant par _long, _larg ou _ep => dimension affichable sur l'étiquette. */    
    public static boolean estDimension(String nomCol)
    {
        if (nomCol == null) return false;
        String low = nomCol.toLowerCase();
        return low.endsWith("_long") || low.endsWith("_larg") || low.endsWith("_ep");
    }

    
     /** Rend une étiquette : 1re ligne = clé primaire + libellé (html prioritaire, sinon lib, sinon desc),
        champs = "libellé : valeur" en ligne (clés étrangères et dimensions _long/_larg/_ep). `editOptionsMap` permet l'édition en ligne dans les cartes (éditabilité via containsKey). */    
    public static String renderCarte(String nomTable, List<Colonne> colonnes, ResultSet rs, boolean perime, RenduCtx ctx, String nomColDesc, String nomColLib, int li, String urlParam, Map<String, String> editOptionsMap) throws SQLException
    {
        // --- clé primaire (partie gauche du titre) ---
        StringBuilder tps = new StringBuilder();
        for (Colonne c : colonnes)
        {
            if (!c.pk) continue;
            String v = rs.getString(c.name);
            if (v == null) v = "";
            if (tps.length() > 0) tps.append(" - ");
            tps.append(v.trim());
        }

        // --- libellé affiché à droite de la PK : html, sinon lib, sinon desc ---
        Colonne colTitreLib = null;
        for (Colonne cc : colonnes) if (cc.disp && cc.isHtmlLib()) { colTitreLib = cc; break; }                  // 1. libellé HTML
        if (colTitreLib == null && outilsDivers.notEmpty(nomColLib))
            for (Colonne cc : colonnes) if (cc.name.equals(nomColLib)) { colTitreLib = cc; break; }              // 2. libellé texte
        if (colTitreLib == null && outilsDivers.notEmpty(nomColDesc))
            for (Colonne cc : colonnes) if (cc.name.equals(nomColDesc)) { colTitreLib = cc; break; }             // 3. descriptif
        String titreLib = "";
        if (colTitreLib != null) { String v = rs.getString(colTitreLib.name); if (v != null) titreLib = v; }

        String libData = titreLib.trim().isEmpty() ? tps.toString() : titreLib;   // menus : même libellé

        StringBuilder sb = new StringBuilder();
        sb.append("<div class=\"carte").append(perime ? " cartePerime" : "").append("\">");
        sb.append("<p class=\"pStylePk carteTitre\"><span class=\"carteTitrePk\">")
          .append(outilsDivers.escapeHtml(tps.length() == 0 ? "..." : tps.toString())).append("</span>");
        if (!titreLib.trim().isEmpty())
        {
            sb.append(" <span class=\"carteTitreLib\">");
            sb.append(colTitreLib.isHtmlLib() ? titreLib : outilsDivers.escapeHtml(titreLib));   // HTML rendu tel quel si colonne _libhtml
            sb.append("</span>");
        }
        sb.append("</p>");
        sb.append("<div class=\"carteActions\">")
          .append(displayLineMenu(li, nomTable, urlParam, libData))
          .append("</div>");

        int nb = 0;

        // --- dimension regroupée sur une ligne "Dimensions : L x l x ép" ; emplacement vide = "..." ---
        Colonne colLong = null, colLarg = null, colEp = null;
        for (Colonne c : colonnes)
        {
            if (!estDimension(c.name)) continue;
            String low = c.name.toLowerCase();
            if      (low.endsWith("_long")) { if (colLong == null) colLong = c; }
            else if (low.endsWith("_larg")) { if (colLarg == null) colLarg = c; }
            else                            { if (colEp   == null) colEp   = c; }
        }
        boolean hasDim = (colLong != null && rs.getString(colLong.name) != null)  || (colLarg != null && rs.getString(colLarg.name) != null) || (colEp != null && rs.getString(colEp.name) != null);
        if (hasDim)
        {
            String segLong = (colLong != null && rs.getString(colLong.name) != null) ? outilsDivers.escapeHtml(rs.getString(colLong.name).trim()) : "...";
            String segLarg = (colLarg != null && rs.getString(colLarg.name) != null) ? outilsDivers.escapeHtml(rs.getString(colLarg.name).trim()) : "...";
            String segEp   = (colEp != null && rs.getString(colEp.name) != null) ? outilsDivers.escapeHtml(rs.getString(colEp.name).trim()) : "...";
            sb.append("<div class=\"carteChps\" title=\"Dimensions\">");
            sb.append("<span class=\"carteLabel\">Dimensions&nbsp;: </span> ");
            sb.append("<span class=\"carteDim\">").append(segLong).append(" × ").append(segLarg).append(" × ").append(segEp).append("</span>");
            sb.append("</div>");
            nb++;   // la ligne Dimensions compte pour un champ
        }

        for (int i = 0; i < colonnes.size() && nb < 8; i++)
        {
            Colonne c = colonnes.get(i);
            if (!c.disp) continue;
            // --- sélection des champs affichés : hors PK et libellé (déjà dans le titre), clés étrangères et dimensions (_long/_larg/_ep) ---
            if (c.pk) continue;
            boolean estLib     = outilsDivers.notEmpty(nomColLib)     && c.name.equals(nomColLib);
            boolean estLibHtml = colTitreLib != null   && c.name.equals(colTitreLib.name);
            if (estLib || estLibHtml) continue;
            boolean estDim = estDimension(c.name);   // déjà regroupées dans la ligne "Dimensions" ci-dessus
            if (estDim) continue;
            // --- champ masqué si null (mais affiché vide si éditable en ligne) ---
            String raw = rs.getString(c.idx);
            if (raw == null && !editOptionsMap.containsKey(c.name)) continue;
            // libellé du champ : comment, sinon nom technique
            String lbl = outilsDivers.notEmpty(c.comment) ? c.comment : c.name;
            sb.append("<div class=\"carteChps\" title=\"").append(outilsDivers.escapeHtml(lbl)).append("\">");
            sb.append("<span class=\"carteLabel\">").append(outilsDivers.escapeHtml(lbl)).append("&nbsp;: </span> ");
            boolean editable = editOptionsMap.containsKey(c.name);
            String editOpt = editable ? editOptionsMap.get(c.name) : "";
            sb.append(cellContenu(c, rs, c.idx, perime, ctx, editable, editOpt, urlParam));   // réutilise le rendu existant
            sb.append("</div>");
            nb++;
        }
        sb.append("</div>");
        return sb.toString();
    }

    /** Boutons d'action d'une ligne (édition / suppression / duplication / utilisations). */    
    public static String displayLineMenu(int li, String nomTable, String urlParam, String libData)
    {
        String table = outilsDivers.escapeHtml(nomTable);
        String urlJs = outilsDivers.escapeHtml(outilsDivers.escapeJs(urlParam));        // chaîne JS dans attribut href
        String libJs = outilsDivers.escapeHtml(outilsDivers.escapeJs(libData == null ? "" : libData));

        String urlUpdate      = "javascript:FormulaireSaisie('&directory='+directoryJs+'&nomTable=" + table + "&amp;action=update"    + urlJs + "')";
        String urlDelete      = "javascript:drop('&directory='+directoryJs+'&nomTable=" + table + "&amp;action=delete"               + urlJs + "','" + li + "')";
        String urlDuplicate   = "javascript:FormulaireSaisie('&directory='+directoryJs+'&nomTable=" + table + "&amp;action=dupliquer" + urlJs + "')";
        String urlUtilisation = "javascript:EcrUtilisation('&directory='+directoryJs+'&nomTable=" + table + urlJs + "&amp;libData="    + libJs + "')";

        String editLink        = "<a id=\"edit" + li + "\" href=\"" + urlUpdate      + "\"><img class=\"actionIcon\" src=\"../Img/b_edit.png\"    border=\"0\" data-tooltipright=\"Modification\"/></a>";
        String deleteLink      = "<a id=\"drop" + li + "\" href=\"" + urlDelete     + "\"><img class=\"actionIcon\" src=\"../Img/supprimer.png\" border=\"0\" data-tooltipright=\"Suppression\"/></a>";
        String duplicateLink   = "<a id=\"dupl" + li + "\" href=\"" + urlDuplicate  + "\"><img class=\"actionIcon\" src=\"../Img/copie-16.png\"  border=\"0\" data-tooltipright=\"Dupliquer\"/></a>";
        String utilisationLink = "<a id=\"util" + li + "\" href=\"" + urlUtilisation + "\"><img class=\"actionIcon\" src=\"../Img/b_search.png\"  border=\"0\" data-tooltipright=\"Interrogation des utilisations\"/></a>";

        return editLink + deleteLink + duplicateLink + utilisationLink;
    }
%>

<%
/*====================================================================================================================================================================================
   0. Session, cache, encodage — AVANT toute écriture dans le flux
====================================================================================================================================================================================== */
session.setMaxInactiveInterval(10800); // 3h
request.setCharacterEncoding("UTF-8");
response.setCharacterEncoding("UTF-8");
response.setContentType("text/html; charset=UTF-8");
response.setHeader("Pragma", "no-cache");
response.setHeader("Cache-Control", "no-cache");
String appVersion = getServletContext().getInitParameter("appVersion");

/*====================================================================================================================================================================================
  1. LIENS Vers WebApp/directory Source
====================================================================================================================================================================================*/
String webApp=request.getContextPath().replaceAll("^(.*\\/\\/)?.*?\\/(.+?)\\/.*|\\/(.+)$", "$2$3");
String directory="SoftIndus";
if (request.getParameter("directory")!=null) directory=request.getParameter("directory");

/*====================================================================================================================================================================================
  2. Connexion Bdd
====================================================================================================================================================================================*/
try
{%>
    <jsp:include page="Trt_ConnectionPostgress.jsp" flush="true">
       <jsp:param name="param" value=""/>
    </jsp:include>
<%}
catch (Exception e)
{%>
    <span class="errGlobal">Erreur de connexion à la base de données. Contactez l'administrateur. <%=e.getMessage()%></span>
<%}

try
{
    /*====================================================================================================================================================================================
       3. Paramètres de requête (parsing sûr)
     ====================================================================================================================================================================================*/
    int debug  = 0;
    int frame  = 0;
    int div    = 0;
    String channel = "";
    String idWindow = "";

    if (request.getParameter("div") != null)    div = 1;
    if (request.getParameter("frame") != null) frame = 1;
    if (outilsDivers.notEmpty(request.getParameter("channel")))  channel  = request.getParameter("channel");
    if (outilsDivers.notEmpty(request.getParameter("idWindow"))) idWindow = request.getParameter("idWindow");
    if (request.getParameter("debug") != null) session.setAttribute("debug", request.getParameter("debug"));
    debug = parseIntSafe(session.getAttribute("debug") != null ? session.getAttribute("debug").toString() : null, 0);

    int nbRowsByPage = 1000;
    int numPage = Math.max(1, parseIntSafe(request.getParameter("numPage"), 1));

    SimpleDateFormat s1  = new SimpleDateFormat("dd/MM/yy HH:mm:ss", Locale.FRANCE);
    SimpleDateFormat shm = new SimpleDateFormat("HH:mm", Locale.FRANCE);
    SimpleDateFormat s1a = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss");
    SimpleDateFormat s2  = new SimpleDateFormat("dd/MM/yy", Locale.FRANCE);
    SimpleDateFormat s2a = new SimpleDateFormat("yyyy-MM-dd");
    DecimalFormat df = new DecimalFormat("#######0.##");
    RenduCtx ctx = new RenduCtx(s1, s2, s1a, s2a, shm, df);   // contexte de rendu unique pour toute la requête

    Connection con = (Connection) session.getAttribute("ConnectionBdd");

    /*====================================================================================================================================================================================
       4. Authentification
     ====================================================================================================================================================================================*/
    if (((session.getAttribute("user_login") == null) || (con == null)) && (request.getParameter("accesKey") == null))
    {
        String contextPath = "/" + webApp + "/" + directory + "/Ecr_Accueil.jsp";%>
        <jsp:include page='Ecr_Connexion.jsp'>
            <jsp:param name="pageNext" value="<%=contextPath%>"/>
            <jsp:param name="msgBienvenue" value="Bienvenue !"/>
        </jsp:include>
    <%}
    else
    {
        String user_login = session.getAttribute("user_login") != null ? session.getAttribute("user_login").toString() : "";
        String nomTable = "";
        String nomSchema = "";
        if (request.getParameter("refObjet") != null) nomTable = request.getParameter("refObjet");
        if (request.getParameter("nomTable") != null) nomTable = request.getParameter("nomTable");
        if (request.getParameter("nomSchema") != null) nomSchema = request.getParameter("nomSchema");

        // --- Sécurité : identifiants SQL contrôlés ---
        if (!outilsSql.isValidSqlIdentifier(nomTable) || (!nomSchema.isEmpty() && !outilsSql.isValidSqlIdentifier(nomSchema)))  throw new SecurityException("Identifiant de table ou de schéma invalide");
        String userLoginSql = outilsSql.escapeSql(user_login);
        String nomTableSql  = outilsSql.escapeSql(nomTable);

        boolean accesCle   = "softIndKeyForTaskSchedule".equals(request.getParameter("accesKey")); // TODO: externaliser dans web.xml
        boolean accesSql   = accesCle || acces.getObjetSqlAcces(con, nomTable, user_login);
        boolean accesEcran = accesCle || acces.getWebPageAcces(con, "Ecr_Formulaire.jsp", user_login);

        if (!accesEcran || !accesSql)
        {%>
            <jsp:include page='Ecr_AccesErreur.jsp'>
                <jsp:param name="frame" value="<%=frame%>"/>
                <jsp:param name="div" value="<%=div%>"/>
            </jsp:include>
        <%}
        else
        {
            /*====================================================================================================================================================================================
               5. Métadonnées de la table et des colonnes
             ====================================================================================================================================================================================*/
            String paramFiltre = "";
            String paramFiltreEncoded = "";
            String filtreType = request.getParameter("filtreType") != null ? request.getParameter("filtreType") : "";
            String nomFiltre  = request.getParameter("nomFiltre")  != null ? request.getParameter("nomFiltre")  : "";
            String paramCond  = request.getParameter("paramCond") != null ? request.getParameter("paramCond").trim() : "and";
            if (!paramCond.equalsIgnoreCase("and") && !paramCond.equalsIgnoreCase("or")) paramCond = "and";

            String nomColDateMAj = "";
            String nomColStatut  = "";
            String nomColLib     = "";
            String nomColDesc    = "";
            String descTable = "";
            String typeObjet = "";
            String lstKey = ";";

            // ==================================================================================
            // Métadonnées de la table
            // ==================================================================================
            DatabaseMetaData metadata = con.getMetaData();
            try (ResultSet rsTables = nomSchema.isEmpty() ? metadata.getTables(con.getCatalog(), null, nomTable, null) : metadata.getTables(con.getCatalog(), nomSchema, nomTable, null))
            {
                if (rsTables.next())
                {
                    descTable = rsTables.getString("REMARKS");
                    typeObjet = rsTables.getString("TABLE_TYPE");
                    nomSchema = rsTables.getString("TABLE_SCHEM");
                }
            }
            if (descTable == null) descTable = nomTable;

            // ==================================================================================
            // Clé primaire
            // ==================================================================================
            try (ResultSet rsClefs = metadata.getPrimaryKeys(con.getCatalog(), null, nomTable))
            {
                while (rsClefs.next()) lstKey += rsClefs.getString("COLUMN_NAME") + ";";
            }

            // ==================================================================================
            // Préférences d affichage colonnes (adx_tbleDisp)
            // ==================================================================================
            String refPage = "Ecr_Formulaire.jsp";
            String refObjet = nomTable;
            String urlColDisp = "";
            String urlColDispBdd = "";
            try
            (
                Statement stColDisp = con.createStatement();
                ResultSet rsColDisp = stColDisp.executeQuery( "select disp_url from adx_tbleDisp where disp_refPage='" + refPage + "' and disp_refObjet='" + nomTableSql + "' and user_login='" + userLoginSql + "'");
            )
            {
                if (rsColDisp.next()) urlColDispBdd = ";" + rsColDisp.getString("disp_url");
            }

            	// ================================================================================== ==================================================================================
            // Mode d affichage tableau / étiquettes.
            // État piloté par l URL (dispMode=card|table), bascule via le bouton du bandeau : le choix explicite de l'utilisateur est TOUJOURS prioritaire.
            // ================================================================================== ==================================================================================
            String dispMode = request.getParameter("dispMode");
            boolean modeCarte = "card".equals(dispMode);
            if (dispMode == null || dispMode.trim().isEmpty())
            {
                try
                (
                    Statement stPres = con.createStatement();
                    ResultSet rsPres = stPres.executeQuery("select 1 from adx_objetsql where osql_name='" + nomTableSql + "' and osql_presentation ilike '%\"display\"%card%'");
                )
                { modeCarte = rsPres.next(); }
                catch (Exception ePres) { logErr(ePres); }   // table absente de adx_objetsql => vue tableau
            }

            // ==================================================================================
            // Styles de libellés : UNE SEULE requête
            // ==================================================================================
            Map<String, String> stylesMap = new HashMap<String, String>();
            try
            (
                Statement stStyle = con.createStatement();
                ResultSet rsStyle = stStyle.executeQuery("select label_pattern, label_style from adx_labelstyle");
            )
            {
                while (rsStyle.next()) stylesMap.put(rsStyle.getString(1), rsStyle.getString(2));
            }

            // ==================================================================================
            // Clés étrangères -> map colonne locale / Fk
            // ==================================================================================
            Map<String, Fk> fkByColumn = new HashMap<String, Fk>();
            try (ResultSet rsFk = metadata.getImportedKeys(con.getCatalog(), null, nomTable))
            {
                while (rsFk.next())
                {
                    Fk fk = new Fk();
                    fk.pkTable  = rsFk.getString("PKTABLE_NAME");
                    fk.pkSchema = rsFk.getString("PKTABLE_SCHEM");
                    fk.pkColumn = rsFk.getString("PKCOLUMN_NAME");
                    fk.fkColumn = rsFk.getString("FKCOLUMN_NAME");
                    fk.pkName   = rsFk.getString("PK_NAME");
                    fk.fkName   = rsFk.getString("FK_NAME");
                    // libellé de la table mère : *_libhtml prioritaire, sinon premier *_lib
                    try (ResultSet rsLibFk = metadata.getColumns(con.getCatalog(), fk.pkSchema, fk.pkTable, null))
                    {
                        while (rsLibFk.next())
                        {
                            String libCol = rsLibFk.getString("COLUMN_NAME");
                            if (libCol.indexOf("_libhtml") >= 0) fk.lib = libCol;
                            else if (libCol.indexOf("_lib") >= 0)
                            {
                                if (fk.lib == null)   fk.lib    = libCol;
                                if (fk.libTxt == null) fk.libTxt = libCol;   // libellé texte pour les datalists (jamais _libhtml)
                            }
                            else if (libCol.indexOf("_style")>=0 && (fk.fkColumnStyle==null)) fk.fkColumnStyle =libCol;
                        }
                    }
                    fkByColumn.put(fk.fkColumn, fk);
                }
            }
            // clé multiple : deux Fk qui partagent le même nom de contrainte
            Fk prevFk = null;
            for (Fk fk : fkByColumn.values())
            {
                if ((prevFk != null) && (fk.fkName != null) && (fk.fkName.equals(prevFk.fkName))) { fk.cleMultiple = true; prevFk.cleMultiple = true; }
                prevFk = fk;
            }

            // ==================================================================================
            // Colonnes -> List<Colonne>
            // ==================================================================================
            List<Colonne> colonnes = new ArrayList<Colonne>();
            int numMeta = 0;   // compteur de position physique (1-based) dans "select table.*"
            String sqlCond = "";
            try (ResultSet rsColumns = metadata.getColumns(con.getCatalog(), nomSchema, nomTable, null))
            {
                while (rsColumns.next())
                {
                    try
                    {
                        Colonne c = new Colonne();
                        c.name    = rsColumns.getString("COLUMN_NAME");
                        c.type    = rsColumns.getString("TYPE_NAME");
                        c.size    = rsColumns.getInt("COLUMN_SIZE");
                        c.nullable      = "YES".equalsIgnoreCase(rsColumns.getString("IS_NULLABLE"));
                        c.autoIncrement = "YES".equalsIgnoreCase(rsColumns.getString("IS_AUTOINCREMENT"));
                        c.comment = outilsDivers.notEmpty(rsColumns.getString("REMARKS")) ? rsColumns.getString("REMARKS") : c.name;
						c.comment = c.comment.trim(); 
                        c.defaut  = rsColumns.getString("COLUMN_DEF");
                        if (c.defaut != null && c.defaut.indexOf("'") >= 0) c.defaut = c.defaut.split("'")[1];
                        c.pk = lstKey.indexOf(";" + c.name + ";") >= 0;
                        c.fk = fkByColumn.get(c.name);

                        // colonnes "spéciales" détectées par nom
                        if (c.name.indexOf("dateimport") >= 0 || c.name.indexOf("usermodt") >= 0) nomColDateMAj = c.name;
                        else if (c.name.indexOf("_statut") >= 0) nomColStatut = c.name;
                        else if (c.name.indexOf("_lib") >= 0)     nomColLib = c.name;
                        else if (c.name.indexOf("_desc") >= 0)    nomColDesc = c.name;

                        // affichage selon préférences utilisateur (=on historique et =true écrit par Ecr_TbleDisp.jsp)
                        boolean colOn = urlColDispBdd.indexOf(";" + c.comment + "=on") >= 0 || urlColDispBdd.indexOf(";" + c.comment + "=true") >= 0;
                        if (outilsDivers.isEmpty(urlColDispBdd) || colOn) { c.disp = true;  urlColDisp += c.comment + "=true;"; }
                        else { c.disp = false; urlColDisp += c.comment + "=false;"; }

                        // style : priorité "table.colonne", sinon "colonne" (pattern le plus long)
                        c.style = stylesMap.get(refObjet + "." + c.name);
                        if (c.style == null) c.style = stylesMap.get(c.name);

                        // ==================================================================================
                        // ---- Filtre utilisateur sur cette colonne (exécuté en PostgreSQL) ----
                        // ==================================================================================
                        String valFiltre = request.getParameter(c.name);
                        if (valFiltre != null && !valFiltre.trim().isEmpty())
                        {
                            String cond = buildFilterCond(nomTable, c.name, c.type, valFiltre);
                            if (cond != null)
                            {
                                if (!sqlCond.isEmpty()) sqlCond += " " + paramCond + " ";
                                sqlCond += cond;
                            }
                            paramFiltre += "&" + c.name + "=" + valFiltre.replace("'", "\\'");
                            paramFiltreEncoded += "&" + c.name + "=" + outilsDivers.escapeJs(valFiltre.replace("'", "\\'"));
                        }
                        c.idx = ++numMeta;
                        colonnes.add(c);
                    }
                    catch (Exception eCol) {%><%=eCol.getMessage()%><%}
                }
            }

            if (request.getParameter("filtreType") != null)
            {
                paramFiltre += "&filtreType=" + request.getParameter("filtreType");
                paramFiltreEncoded += "&filtreType=" + outilsDivers.escapeJs(request.getParameter("filtreType"));
            }

            /*====================================================================================================================================================================================
               6. Champs supplémentaires (adx_objetsql, JSON) + 6bis. Édition en ligne (osql_chpseditable)
             ====================================================================================================================================================================================*/
            String sqlChpsSup  = "";
            String sqlWhereSup = "";
            String[] colNameSup   = new String[0];
            String[] colLabelSup  = new String[0];
            String[] colPosLink   = new String[0];
            String[] colKeySup    = new String[0];

            // --- 6bis : édition en ligne : colonnes éditables + options pré-calculées UNE fois (aucun SQL dans les boucles de rendu) ---
            List<String> colEdit = new ArrayList<String>();
            Map<String, String> editOptionsMap = new HashMap<String, String>();

            try
            (
                Statement stObjSql = con.createStatement();
                ResultSet rsObjSql = stObjSql.executeQuery("select osql_chpsext, osql_chpseditable from adx_objetsql where osql_name='" + nomTableSql + "'");
            )
            {
                if (rsObjSql.next())
                {
                    String osqlChpsExt = rsObjSql.getString("osql_chpsext");
                    if (osqlChpsExt != null)
                    {
                    try (JsonReader jsonReader = Json.createReader(new StringReader(osqlChpsExt)))
                    {
                        JsonObject jsonObject = jsonReader.readObject();
                        JsonArray jSonColName   = jsonObject.getJsonArray("colName");
                        JsonArray jSonColLabel  = jsonObject.getJsonArray("colLabel");
                        JsonArray jSonColPosLink = jsonObject.getJsonArray("colPosLink");

                        if (jSonColName != null && jSonColLabel != null && jSonColPosLink != null)   // garde-fou : JSON sans colName/colLabel/colPosLink ne doit pas casser
                        {
                        colNameSup   = new String[jSonColName.size()];
                        colLabelSup  = new String[jSonColLabel.size()];
                        colPosLink   = new String[jSonColPosLink.size()];
                        colKeySup    = new String[colNameSup.length];
                        for (int i = 0; i < colNameSup.length; i++) { colNameSup[i] = jSonColName.getJsonString(i).getString(); colKeySup[i] = "IK"; }
                        for (int i = 0; i < colPosLink.length; i++)  colPosLink[i] = jSonColPosLink.getJsonString(i).getString();
                        for (int i = 0; i < colLabelSup.length; i++) colLabelSup[i] = jSonColLabel.getJsonString(i).getString();

                        for (int i = 0; i < colLabelSup.length; i++)
                        {
                            String linkTable = colNameSup[i].split("\\.")[0];
                            int nbKey = 0;
                            try (ResultSet rsEk = nomSchema.isEmpty() ? metadata.getExportedKeys(con.getCatalog(), null, nomTable) : metadata.getExportedKeys(con.getCatalog(), nomSchema, nomTable))
                            {
                                while (rsEk.next())
                                {
                                    if (!rsEk.getString("FKTABLE_NAME").equals(linkTable)) continue;
                                    colKeySup[i] = "EK";
                                    if (nbKey == 0) sqlChpsSup += ", ( select string_agg(" + colNameSup[i] + ",'<br>') from " + linkTable + " where ";
                                    if (nbKey >= 1)  sqlChpsSup += " and ";
                                    sqlChpsSup += rsEk.getString("FKTABLE_NAME") + "." + rsEk.getString("FKCOLUMN_NAME") + "=" + rsEk.getString("PKTABLE_NAME") + "." + rsEk.getString("PKCOLUMN_NAME");
                                    nbKey++;
                                }
                            }
                            if (colKeySup[i].equals("EK"))
                            {
                                sqlChpsSup += " ) as \"" + colLabelSup[i] + "\" ";
                            }
                            else
                            {
                                String aliasColName = colNameSup[i].replace(".", "Alias" + colPosLink[i] + ".");
                                sqlChpsSup += ", " + aliasColName + " as \"" + colLabelSup[i] + "\" ";
                                String valFiltreSup = request.getParameter(colLabelSup[i]);
                                if (valFiltreSup != null && !valFiltreSup.trim().isEmpty())
                                {
                                    paramFiltre += "&" + colLabelSup[i] + "=" + valFiltreSup.replace("'", "\\'");
                                    paramFiltreEncoded += "&" + colLabelSup[i] + "=" + outilsDivers.escapeJs(valFiltreSup.replace("'", "\\'"));

                                    String v = valFiltreSup.trim();
                                    if (v.contains(";") || v.contains("--")) { /* rejeté */ }
                                    else if (v.lastIndexOf("*") == v.length()-1 || v.indexOf("*") == 0)  sqlWhereSup += " and " + aliasColName + " ilike '" + outilsSql.escapeSql(v.replace("*","%")) + "'";
                                    else if (v.toLowerCase().trim().equals("is null") || v.toLowerCase().trim().equals("is not null") || v.toLowerCase().trim().replaceAll("\\s+"," ").contains("in ("))
                                        sqlWhereSup += " and " + aliasColName + " " + outilsSql.escapeSql(v);
                                    else
                                        sqlWhereSup += " and " + aliasColName + " = '" + outilsSql.escapeSql(v) + "'";
                                }
                            }
                        }
                        }   // fin garde-fou (jSonColName != null && ...)
                    }
                    }

                    // --- 6bis : osql_chpseditable accepte plusieurs écritures : "col1;col2", "col1,col2", [col1,col2], ["col1","col2"] ...
                    // Parsing tolérant (la valeur peut être saisie à la main, JSON strict pas obligatoire)
                    String osqlChpsEditable = rsObjSql.getString("osql_chpseditable");
                    if (osqlChpsEditable != null && !osqlChpsEditable.trim().isEmpty())
                    {
                        String sEdit = osqlChpsEditable.trim();
                        sEdit = sEdit.replace("[", "").replace("]", "").replace("{", "").replace("}", "").replace("\"", "").replace("'", "").trim();
                        for (String s : sEdit.split("[;,]"))
                        {
                            s = s.trim();
                            if (!s.isEmpty() && outilsSql.isValidSqlIdentifier(s))  colEdit.add(s);   // rejette silencieusement toute valeur non identifiant
                        }
                    }
                }
            }
			
			/*====================================================================================================================================================================================
               6.b LIEN vers la table liée , contrôle les paramètres via… et ajoute la condition SQL EXISTS.
             ====================================================================================================================================================================================*/
			String viaTable = request.getParameter("viaTable");
			String viaCol = request.getParameter("viaCol");
			String viaFiltreCol = request.getParameter("viaFiltreCol");
			String viaFiltreVal = request.getParameter("viaFiltreVal");

			boolean viaDemande =viaTable != null || viaCol != null || viaFiltreCol != null || viaFiltreVal != null;
			boolean viaActif =viaTable != null && !viaTable.trim().isEmpty() &&
				viaCol != null && !viaCol.trim().isEmpty() &&
				viaFiltreCol != null && !viaFiltreCol.trim().isEmpty() &&
				viaFiltreVal != null && !viaFiltreVal.trim().isEmpty();
			if (viaDemande && !viaActif)throw new SecurityException("Filtre de relation incomplet");

			String sqlVia = "";
			String paramVia = "";
			if (viaActif)
			{
				if (!outilsSql.isValidSqlIdentifier(viaTable) || !outilsSql.isValidSqlIdentifier(viaCol) || !outilsSql.isValidSqlIdentifier(viaFiltreCol)) throw new SecurityException("Identifiant de relation invalide");
				
				if (!colonneExiste(metadata, con.getCatalog(), nomSchema,  viaTable, viaCol) ||
					!colonneExiste(metadata, con.getCatalog(), nomSchema, viaTable, viaFiltreCol) ||
					!colonneExiste(metadata, con.getCatalog(), nomSchema, nomTable, viaCol))
					throw new SecurityException("Colonnes de relation invalides");

				sqlVia =" and exists (select 1 from \"" + nomSchema + "\".\"" + viaTable + "\" via_filter where via_filter.\"" + viaCol + "\" = " +
					nomTable + ".\"" + viaCol + "\" and via_filter.\"" + viaFiltreCol + "\" = '" +
					outilsSql.escapeSql(viaFiltreVal) + "')";

				paramVia ="&viaTable=" + outilsDivers.percentEncode(viaTable) +"&viaCol=" + outilsDivers.percentEncode(viaCol) +"&viaFiltreCol=" + outilsDivers.percentEncode(viaFiltreCol) +"&viaFiltreVal=" + outilsDivers.percentEncode(viaFiltreVal);
				paramFiltre += paramVia;
				paramFiltreEncoded += paramVia;
			}

			/*====================================================================================================================================================================================
            // Options d'édition pré-calculées UNE fois par colonne éditable (FK / booléen) :
            // c'est le point de performance clé : 1 requête par COLONNE, pas par CELLULE.
			====================================================================================================================================================================================*/

            for (Colonne c : colonnes)
            {
                if (!colEdit.contains(c.name) || c.pk || c.autoIncrement) continue;
                editOptionsMap.put(c.name, buildEditOptions(c, con));
            }
            colEdit.retainAll(editOptionsMap.keySet());

            // Mise en session pour Trt_UpdateCell.jsp (revalidation serveur des colonnes éditables)
            session.setAttribute("colEdit_" + nomTable, colEdit);

            /*====================================================================================================================================================================================
               7. Génération de la requête
            ====================================================================================================================================================================================*/
            StringBuilder sqlSelect = new StringBuilder("select " + nomTable + ".* ");
            StringBuilder sqlJoin   = new StringBuilder(" from \"" + nomSchema + "\"." + nomTable + " \n");
            StringBuilder sqlOrder  = new StringBuilder();

            for (int i = 0; i < colonnes.size(); i++)
            {
                Colonne c = colonnes.get(i);
                boolean linkChpsSup = false;
                for (int cpl = 0; cpl < colPosLink.length; cpl++) { if ((Integer.parseInt(colPosLink[cpl]) == i) && (colKeySup[cpl].equals("IK"))) linkChpsSup = true; }

                if ((c.hasFk()) && (c.hasFkLib() || c.hasFkStyle() || linkChpsSup))   // hasFk() garde-fou anti-NPE
                {
                    String aliasTable = c.fk.pkTable + "Alias" + i;
                    if (c.hasFkLib())   sqlSelect.append(" , ").append(aliasTable).append(".").append(c.fk.lib).append(" as ").append(c.fk.fkColumn).append("Compl");
                    if (c.hasFkStyle()) sqlSelect.append(" , ").append(aliasTable).append(".").append(c.fk.fkColumnStyle).append(" as ").append(c.fk.fkColumn).append("Style");
                    if (c.nullable) sqlJoin.append(" left ");
                    sqlJoin.append(" join \"").append(c.fk.pkSchema).append("\".\"").append(c.fk.pkTable).append("\" as ").append(aliasTable)
                           .append(" on ").append(aliasTable).append(".").append(c.fk.pkColumn).append("=").append(nomTable).append(".").append(c.fk.fkColumn).append("\n");
                }
            }
            if (!nomColStatut.isEmpty())
            {
                if (sqlOrder.length() == 0) sqlOrder.append(" order by "); else sqlOrder.append(",");
                sqlOrder.append(nomColStatut).append(" desc");
            }
            if (!nomColDateMAj.isEmpty())
            {
                if (sqlOrder.length() == 0) sqlOrder.append(" order by "); else sqlOrder.append(",");
                sqlOrder.append(nomColDateMAj).append(" desc");
            }
            String sqlWhere = " where (1=1)  " + sqlVia  + (sqlCond.isEmpty() ? "" : " and ( " + sqlCond + " ) ");
            String sqlTable = sqlSelect + " \n" + sqlChpsSup + " \n" + sqlJoin + sqlWhere + " " + sqlWhereSup + " \n" + sqlOrder
                            + "\n OFFSET " + (numPage - 1) * nbRowsByPage + " ROWS \n FETCH FIRST " + nbRowsByPage + " ROW ONLY ";

            /*====================================================================================================================================================================================
               8. Ordre d affichage des colonnes (token #ord: de adx_tbleDisp.disp_url) : tri stable APRES construction du SQL
                  (les alias Alias{i} et sqlChpsSup restent valides), puis traduction des positions des champs supplémentaires.
             ====================================================================================================================================================================================*/
            String dispOrd = "";
            int pOrd = urlColDispBdd.indexOf("#ord:");
            if (pOrd >= 0) dispOrd = urlColDispBdd.substring(pOrd + 5);
            java.util.Map<String,Integer> rangF = new java.util.HashMap<String,Integer>();
            if (!dispOrd.trim().isEmpty())
            {
                int r = 0;
                for (String tok : dispOrd.split(","))
                {
                    String t = tok.trim();
                    if (t.isEmpty()) continue;
                    rangF.put(t, Integer.valueOf(++r));   // accepte le comment OU le nom technique
                }
            }
            final java.util.Map<String,Integer> rangCol = rangF;
            final List<Colonne> colonnesMeta = new ArrayList<Colonne>(colonnes);   // copie de l ordre physique du ResultSet (avant tri)
            Collections.sort(colonnes, new Comparator<Colonne>()
            {
                public int compare(Colonne a, Colonne b)
                {
                    Integer ra = rangCol.get(a.comment); if (ra == null) ra = rangCol.get(a.name);
                    Integer rb = rangCol.get(b.comment); if (rb == null) rb = rangCol.get(b.name);
                    int va = (ra == null) ? Integer.MAX_VALUE : ra.intValue();
                    int vb = (rb == null) ? Integer.MAX_VALUE : rb.intValue();
                    return (va < vb) ? -1 : ((va > vb) ? 1 : 0);   // tri stable : rang égal => ordre physique conservé
                }
            });
            final java.util.Map<String,Integer> posNew = new java.util.HashMap<String,Integer>();
            for (int i = 0; i < colonnes.size(); i++) posNew.put(colonnes.get(i).name, Integer.valueOf(i));

            %>
            <html>
            <head>
            <meta HTTP-EQUIV="PRAGMA" CONTENT="NO-CACHE"/>
            <meta HTTP-EQUIV="Cache-Control" content="no-cache"/>
            <meta HTTP-EQUIV="Expires" CONTENT="-1"/>
            <meta charset="UTF-8"/>
            <link rel="shortcut icon" href="/<%=webApp%>/Commun/Img/factory.png"/>
            <!-- Permet de récupérer dans le javascript le chemin absolu d'une application web -->
            <script language="javascript">
            var basePathFromJsp = '/<%=webApp%>/';
            </script>
            <link rel="stylesheet" type="text/css" media="screen" href="../Css/style.css?Version<%=outilsDivers.escapeHtml(appVersion)%>"/>
            <link rel="stylesheet" type="text/css" media="screen" href="../Css/contextMenu.css?Version<%=outilsDivers.escapeHtml(appVersion)%>"/>
            <link rel="stylesheet" type="text/css" media="screen" href="../Css/toolBar.css?Version<%=outilsDivers.escapeHtml(appVersion)%>"/>
            <link rel="stylesheet" type="text/css" media="print" href="../Css/stylePrint.css?Version<%=outilsDivers.escapeHtml(appVersion)%>"/>
			<style> .cellBatchModified { background-color: #fff3cd !important; } </style>
            <title><%=outilsDivers.escapeHtml(descTable)%></title>
            <script type="text/javascript" src="../JavaScript/jquery-3.5.1.js"></script>
            <script type="text/javascript" src="../JavaScript/html2canvas.js"></script>
            <script type="text/javascript" src="../JavaScript/jspdf.min.js"></script>
            <script type="text/javascript" src="../JavaScript/jspdf.plugin.autotable.min.js"></script>
            <script type="text/javascript" src="../JavaScript/outilsTable.js?Version<%=outilsDivers.escapeHtml(appVersion)%>"></script>
            <script type="text/javascript" src="../JavaScript/outilsFormulaire.js?Version<%=outilsDivers.escapeHtml(appVersion)%>"></script>
            <script type="text/javascript" src="../JavaScript/outilsContextMenu.js?Version<%=outilsDivers.escapeHtml(appVersion)%>"></script>
            <script type="text/javascript" src="../JavaScript/outilsBdd.js?Version<%=outilsDivers.escapeHtml(appVersion)%>"></script>
            <script type="text/javascript" src="../JavaScript/outilsSqlEditor.js?Version<%=outilsDivers.escapeHtml(appVersion)%>"></script>

            <script type="text/javascript" charset="utf-8">
            var debug = 0;
            var nomTableJs = '<%=outilsDivers.escapeJs(nomTable)%>';
            var nomSchemaJs = '<%=outilsDivers.escapeJs(nomSchema)%>';
            var directoryJs = '<%=outilsDivers.escapeJs(directory)%>';
			var viaParamsJs = '<%=outilsDivers.escapeJs(paramVia)%>';
            var modeCarteJs = <%=modeCarte%>;
			var batchMode = false;
			var batchSaving = false;
			var batchChanges = {};

            function retour() {document.location="Ecr_Formulaire.jsp?directory=<%=directory%>&nomTable=<%=nomTable%>";	}

            window.addEventListener('message', function (e)
            {
                try {
                    var data = JSON.parse(e.data);
                    var chan = data.channel;
                    if ((document.getElementById(chan) != null) && (data.nbLine == 0))
                    {
                        var elt = document.querySelector("label[for=" + chan + "]");
                        if (elt) { elt.style.background = '#E8E8E8'; elt.style.textDecoration = 'line-through 1px'; elt.style.color = '#555555'; }
                    }
                } catch (err) { /* message non JSON : ignoré */ }
            });

            function sendToParent()
            {
                var nbLine = modeCarteJs ? document.querySelectorAll('.carte').length
                    : (document.getElementById("table1") ? document.getElementById("table1").tBodies[0].rows.length : 0);
                window.parent.postMessage(JSON.stringify({ channel: '<%=outilsDivers.escapeHtml(channel)%>', nbLine: nbLine }), '*');
            }

            function getXhr() { return new XMLHttpRequest(); }

            function exportCsv(paramUrl)
            {
                var xhr = getXhr();
                xhr.onreadystatechange = function ()
                {
                    if (xhr.readyState == 4) document.location = "..\\..\\" + xhr.responseText;
                };
                xhr.open("POST", "<%=response.encodeURL("Trt_ExportTableToCsv.jsp")%>");
                xhr.setRequestHeader('Content-Type', 'application/x-www-form-urlencoded');
                xhr.send(paramUrl);
            }

            function displayAction() { document.getElementById("dropChecked").style.visibility = "visible"; }

            function dropChecked()
            {
                var nbck = getNbChecked("ck");
                setNbDrop(nbck);
                setConfirmation(false);
                if (!window.confirm("Etes vous sûr de vouloir supprimer ce(s) enregistrement(s) ?")) return;
                var checkboxes = document.querySelectorAll('input[type="checkbox"]');
                for (var i = 0; i < checkboxes.length; i++)
                {
                    var idck = checkboxes[i].id;
                    if ((idck.indexOf("ck") == 0) && (document.getElementById(idck).checked == true))
                    {
                        var lnk = document.getElementById(idck.replace("ck", "drop"));
                        if (lnk != null) lnk.click();
                    }
                }
            }

            function importCsv(paramUrl)
            {
                var xhr = getXhr();
                xhr.onreadystatechange = function () {
                    if (xhr.readyState == 4) {
                        document.getElementById('divFormulaire').innerHTML = xhr.responseText;
                        document.getElementById('filter').style.display = "block";
                        document.getElementById('divFormulaire').style.display = "block";
                    }
                };
                paramUrl += "&directory=<%=directory%>";
                xhr.open("POST", "<%=response.encodeURL("Ecr_ImportParcourir.jsp")%>", false);
                xhr.setRequestHeader('Content-Type', 'application/x-www-form-urlencoded');
                xhr.send(paramUrl);
            }

            /* ================================================================
               Édition en ligne.
               Clic sur une cellule .cellEdit => select (options dans data-options)
               ou input texte. Sauvegarde par Trt_UpdateCell.jsp (colonne + PK
               revérifiées côté serveur), puis rechargement de la page.
               ================================================================ */
            function editCell(td)
            {
                if (batchSaving || td.dataset.editing === '1') return;
                var key = batchKey(td);
                var pending = batchMode ? batchChanges[key] : null;
                var old;
                if (batchMode)
                {
                    if (pending) old = pending.newValue === null ? '' : pending.newValue;
                    else old = td.dataset.null === 'true' ? '' : (td.dataset.raw || '');
                    if (td._batchOriginalHtml === undefined) td._batchOriginalHtml = td.innerHTML;
                }
                else
                {
                    old = td.innerText.replace(/^\s+/, '').replace(/\s+$/, '');
                    if (old === '\u00A0' || old === '') old = '';
                }
                td.dataset.old = old;
                td.dataset.editing = '1';
                var opts = td.dataset.options || '';
                var ctl;
                if (opts !== '')
                {
                    ctl = document.createElement('select');
                    ctl.style.width = '100%';
                    ctl.innerHTML = '<option value=""></option>' + opts;
                    var found = false;
                    for (var i = 0; i < ctl.options.length; i++)
                    {
                        if (ctl.options[i].value === old) { ctl.selectedIndex = i; found = true; break; }
                    }
                    if (!found && old !== '')
                    {
                        var currentOption = document.createElement('option');
                        currentOption.value = old;
                        currentOption.textContent = old;
                        ctl.appendChild(currentOption);
                        ctl.value = old;
                    }
                    ctl.onchange = function () { commitEdit(td, ctl.value, ctl.options[ctl.selectedIndex] ? ctl.options[ctl.selectedIndex].text : ctl.value); };
                    ctl.onblur = function () { window.setTimeout(function () { blurEdit(td); }, 0); };
                    ctl.onkeydown = function (ev) { if (ev.key === 'Escape') cancelEdit(td); };
                }
                else
                {
                    ctl = document.createElement('input');
                    ctl.type = 'text';
                    ctl.style.width = '100%';
                    ctl.value = old;
                    ctl.onkeydown = function (ev)
                    {
                        if (ev.key === 'Enter') { commitEdit(td, ctl.value, ctl.value); return false; }
                        if (ev.key === 'Escape') cancelEdit(td);
                        return true;
                    };
                    ctl.onblur = function () { window.setTimeout(function () { blurEdit(td); }, 0); };
                }
                td.textContent = '';
                td.appendChild(ctl);
                var nullBox = null;
                if (batchMode && td.dataset.nullable === 'true')
                {
                    nullBox = document.createElement('input');
                    nullBox.type = 'checkbox';
                    nullBox.dataset.batchNull = '1';
                    nullBox.title = 'Valeur NULL';
                    nullBox.checked = pending ? pending.newValue === null : td.dataset.null === 'true';
                    nullBox.style.marginLeft = '4px';
                    ctl.disabled = nullBox.checked;
                    nullBox.onchange = function ()
                    {
                        ctl.disabled = nullBox.checked;
                        commitEdit(td, nullBox.checked ? null : ctl.value, nullBox.checked ? 'NULL' : ctl.value);
                    };
                    td.appendChild(document.createTextNode(' NULL'));
                    td.appendChild(nullBox);
                }
                if (nullBox && nullBox.checked) nullBox.focus();
                else ctl.focus();
            }

            function blurEdit(td)
            {
                if (td.dataset.editing !== '1' || td.contains(document.activeElement)) return;
                if (!batchMode) { cancelEdit(td); return; }
                var nullBox = td.querySelector('input[data-batch-null="1"]');
                var ctl = td.querySelector('select, input[type="text"]');
                if (!ctl) { cancelEdit(td); return; }
                var value = nullBox && nullBox.checked ? null : ctl.value;
                var display = value === null ? 'NULL' : value;
                if (value !== null && ctl.tagName === 'SELECT' && ctl.options[ctl.selectedIndex]) display = ctl.options[ctl.selectedIndex].text;
                commitEdit(td, value, display);
            }

            function commitEdit(td, newValue, displayValue)
            {
                if (td.dataset.editing !== '1') return;
                td.dataset.editing = '0';
                saveCell(td, newValue, displayValue);
            }

            function cancelEdit(td)
            {
                if (td.dataset.editing !== '1') return;
                td.dataset.editing = '0';
                if (batchMode) renderBatchCell(td);
                else location.reload();
            }

            function saveCell(td, newVal, displayValue)
            {
                if (batchMode)
                {
                    stageBatchCell(td, newVal, displayValue);
                    renderBatchCell(td);
                    return;
                }
                if (newVal === td.dataset.old) { location.reload(); return; }
                var params = 'nomTable=' + encodeURIComponent(nomTableJs)
                           + '&nomSchema=' + encodeURIComponent(nomSchemaJs)
                           + '&col=' + encodeURIComponent(td.dataset.col)
                           + '&val=' + encodeURIComponent(newVal);
                var pk = (td.dataset.pk || '').replace(/^\&/, '').split('&');
                for (var i = 0; i < pk.length; i++)
                {
                    if (!pk[i]) continue;
                    var kv = pk[i].split('=');
                    params += '&' + encodeURIComponent(kv[0]) + '=' + encodeURIComponent(kv.length > 1 ? kv.slice(1).join('=') : '');
                }
                var xhr = getXhr();
                xhr.onreadystatechange = function ()
                {
                    if (xhr.readyState == 4)
                    {
                        if (xhr.responseText.indexOf('OK') === 0) location.reload();
                        else { alert('Modification refusée : ' + xhr.responseText); location.reload(); }
                    }
                };
                xhr.open("POST", "<%=response.encodeURL("Trt_UpdateCell.jsp")%>");
                xhr.setRequestHeader('Content-Type', 'application/x-www-form-urlencoded');
                xhr.send(params);
            }

            function batchKey(td)
            {
                var tr = td.closest('tr');
                return tr ? JSON.stringify([tr.dataset.pkJson, td.dataset.col]) : '';
            }

            function stageBatchCell(td, newValue, displayValue)
            {
                var tr = td.closest('tr');
                if (!tr || !tr.dataset.pkJson) return;
                var key = batchKey(td);
                var oldValue = td.dataset.null === 'true' ? null : (td.dataset.raw || '');
                if (oldValue === newValue) delete batchChanges[key];
                else
                {
                    batchChanges[key] = {
                        pkJson: tr.dataset.pkJson,
                        col: td.dataset.col,
                        oldValue: oldValue,
                        newValue: newValue,
                        displayValue: displayValue === undefined || displayValue === null ? (newValue === null ? 'NULL' : newValue) : displayValue
                    };
                }
                if (batchChanges[key]) td.classList.add('cellBatchModified');
                else td.classList.remove('cellBatchModified');
                updateBatchBar();
            }

            function renderBatchCell(td)
            {
                var change = batchChanges[batchKey(td)];
                td.dataset.editing = '0';
                if (!change)
                {
                    if (td._batchOriginalHtml !== undefined) td.innerHTML = td._batchOriginalHtml;
                    td.classList.remove('cellBatchModified');
                    return;
                }
                td.classList.add('cellBatchModified');
                td.textContent = '';
                var span = document.createElement('span');
                span.textContent = change.newValue === null ? 'NULL' : change.displayValue;
                if (change.newValue === null) span.style.fontStyle = 'italic';
                td.appendChild(span);
            }

            function updateBatchBar()
            {
                var count = Object.keys(batchChanges).length;
                var toggle = document.getElementById('batchToggle');
                var save = document.getElementById('batchSave');
                var cancel = document.getElementById('batchCancel');
                var status = document.getElementById('batchStatus');
                if (toggle) { toggle.textContent = batchMode ? 'Quitter l’édition groupée' : 'Activer l’édition groupée'; toggle.disabled = batchSaving; }
                if (save) save.disabled = !batchMode || count === 0 || batchSaving;
                if (cancel) cancel.disabled = !batchMode || batchSaving;
                if (status) status.textContent = batchSaving ? 'Enregistrement en cours...' : (batchMode ? count + ' modification(s) en attente' : '');
            }

            function toggleBatchMode()
            {
                if (batchSaving) return;
                if (!batchMode && document.querySelector('.cellEdit[data-editing="1"]'))
                {
                    alert('Terminez la modification en cours avant d’activer l’édition groupée.');
                    return;
                }
                if (batchMode)
                {
                    if (Object.keys(batchChanges).length > 0 && !confirm('Abandonner toutes les modifications en attente ?')) return;
                    batchMode = false;
                    batchChanges = {};
                    location.reload();
                    return;
                }
                batchMode = true;
                updateBatchBar();
            }

            function cancelBatch()
            {
                if (batchSaving || !batchMode) return;
                if (Object.keys(batchChanges).length > 0 && !confirm('Abandonner toutes les modifications en attente ?')) return;
                batchMode = false;
                batchChanges = {};
                location.reload();
            }

            function flushBatchEditors()
            {
                var editors = document.querySelectorAll('.cellEdit[data-editing="1"]');
                for (var i = 0; i < editors.length; i++)
                {
                    var td = editors[i];
                    var ctl = td.querySelector('select, input[type="text"]');
                    if (!ctl) { cancelEdit(td); continue; }
                    var nullBox = td.querySelector('input[data-batch-null="1"]');
                    var value = nullBox && nullBox.checked ? null : ctl.value;
                    var display = value === null ? 'NULL' : value;
                    if (value !== null && ctl.tagName === 'SELECT' && ctl.options[ctl.selectedIndex]) display = ctl.options[ctl.selectedIndex].text;
                    commitEdit(td, value, display);
                }
            }

            function saveBatch()
            {
                if (batchSaving || !batchMode) return;
                flushBatchEditors();
                var keys = Object.keys(batchChanges);
                if (keys.length === 0) { updateBatchBar(); return; }
                var rows = [];
                var groups = {};
                try
                {
                    for (var i = 0; i < keys.length; i++)
                    {
                        var change = batchChanges[keys[i]];
                        var groupKey = '$' + change.pkJson;
                        if (!groups[groupKey])
                        {
                            groups[groupKey] = { pk: JSON.parse(change.pkJson), changes: [] };
                            rows.push(groups[groupKey]);
                        }
                        groups[groupKey].changes.push({ col: change.col, old: change.oldValue, new: change.newValue });
                    }
                }
                catch (e)
                {
                    alert('Impossible de construire la requête : clé primaire invalide.');
                    return;
                }
                var payload = { nomTable: nomTableJs, nomSchema: nomSchemaJs, rows: rows };
                batchSaving = true;
                updateBatchBar();
                var xhr = getXhr();
                xhr.onreadystatechange = function ()
                {
                    if (xhr.readyState !== 4) return;
                    batchSaving = false;
                    var result = null;
                    try { result = JSON.parse(xhr.responseText); } catch (e) {}
                    if (xhr.status >= 200 && xhr.status < 300 && result && result.ok === true)
                    {
                        batchChanges = {};
                        location.reload();
                        return;
                    }
                    updateBatchBar();
                    var message = result && result.error ? result.error : 'Erreur HTTP ' + xhr.status;
                    alert('Enregistrement refusé : ' + message);
                };
                xhr.open('POST', '<%=response.encodeURL("Trt_UpdateCells.jsp")%>');
                xhr.setRequestHeader('Content-Type', 'application/json; charset=UTF-8');
                xhr.send(JSON.stringify(payload));
            }

			window.addEventListener('beforeunload', function (e)
			{
				if (Object.keys(batchChanges).length > 0)
				{
					e.preventDefault();
					e.returnValue = '';
				}
			});
            /* ================================================================
               Glisser-déposer des colonnes dans le popover "Champs disponibles"
               (Ecr_TbleDisp.jsp injecte son HTML via innerHTML : les <script>
               qu il contient ne s exécutent pas => fonctions hébergées ICI).
               Le réordonnement est appliqué au "drop" (pas au dragover : un
               déplacement DOM de la source annule le drag sous Chrome).
               ================================================================ */
            var dispDragLi = null, dispAfter = null, dispMarque = null;

            function dispDragStart(e, li)
            {
                dispDragLi = li;
                dispAfter = null;
                if (e.dataTransfer)
                {
                    e.dataTransfer.effectAllowed = 'move';
                    try { e.dataTransfer.setData('text/plain', 'disp'); } catch (err) {}
                }
                li.classList.add('dragging');
            }

            function dispDragOver(e, li)
            {
                if (!dispDragLi) return true;
                if (e.preventDefault) e.preventDefault();
                if (e.dataTransfer) e.dataTransfer.dropEffect = 'move';
                var list = document.getElementById('dispList');
                if (!list) return false;
                var items = list.querySelectorAll('.dispItem');
                var after = null;
                for (var i = 0; i < items.length; i++)
                {
                    var it = items[i];
                    if (it === dispDragLi || it === dispMarque) continue;
                    var r = it.getBoundingClientRect();
                    if (e.clientY < r.top + r.height / 2) { after = it; break; }
                }
                dispAfter = after;
                if (dispMarque && dispMarque.parentNode) dispMarque.parentNode.removeChild(dispMarque);
                dispMarque = document.createElement('div');
                dispMarque.className = 'dispMarque';
                if (dispAfter) list.insertBefore(dispMarque, dispAfter);
                else list.appendChild(dispMarque);
                return false;
            }

            function dispDrop(e, li)
            {
                if (!dispDragLi) return false;
                if (e.preventDefault) e.preventDefault();
                var list = document.getElementById('dispList');
                if (list)
                {
                    if (dispMarque && dispMarque.parentNode) dispMarque.parentNode.removeChild(dispMarque);
                    if (dispAfter) list.insertBefore(dispDragLi, dispAfter);
                    else list.appendChild(dispDragLi);
                    dispSauveOrdre();
                }
                dispDragEnd();
                return false;
            }

            function dispDragEnd()
            {										
                dispDragLi = null;
                dispAfter = null;
                if (dispMarque && dispMarque.parentNode) dispMarque.parentNode.removeChild(dispMarque);
                dispMarque = null;
                var items = list.querySelectorAll('.dispItem.dragging');
                for (var i = 0; i < items.length; i++) items[i].classList.remove('dragging');
            }

            function dispSauveOrdre()
            {
                var list = document.getElementById('dispList');
                if (!list) return;
                var items = list.querySelectorAll('.dispItem');
                if (items.length === 0) return;   // popover refermé entre-temps : on ne sauvegarde rien
                var ord = '';
                for (var i = 0; i < items.length; i++)
                {
                    if (i > 0) ord += ',';
                    ord += items[i].getAttribute('data-col');
                }
                var xhr = getXhr();
                xhr.onreadystatechange = function ()
                {
                    if (xhr.readyState == 4)
                    {
                        if (xhr.responseText.indexOf('OK') < 0)
                        {
                            console.error('Ecr_TbleDisp : ' + xhr.responseText);
                            alert("La sauvegarde de l'ordre des colonnes a échoué.");
                        }
                    }
                };
                xhr.open("POST", "<%=response.encodeURL("Ecr_TbleDisp.jsp")%>?action=update&refObjet=" + encodeURIComponent('<%=outilsDivers.escapeJs(refObjet)%>') + "&refPage=" + encodeURIComponent('<%=outilsDivers.escapeJs(refPage)%>') + '&directory=' + encodeURIComponent(directoryJs));
                xhr.setRequestHeader('Content-Type', 'application/x-www-form-urlencoded');
                xhr.send('ord=' + encodeURIComponent(ord));
            }

            /* ================================================================
               Filtres popover : handlers INLINE sur les icônes (setTri attache
               son propre handler de clic sur le <th> et peut stopper la
               propagation ; l'inline s'exécute en premier).
               ================================================================ */
            var popOpen = null;
			
			// Le popover vit dans un <th> du tableau (overflow:hidden) : sur une page courte il est
			// clippé sous la boîte du tableau. On le reparente vers <body> en coordonnées page.
			function filtrePositionne(pop)
			{
				if (!pop._th) pop._th = pop.parentNode;          // mémorise le <th> d'origine (une seule fois)
				var th = pop._th;
				if (!th || !th.getBoundingClientRect) return;
				var r = th.getBoundingClientRect();
				if (pop.parentNode !== document.body) document.body.appendChild(pop);
				pop.style.left = (r.left + window.pageXOffset) + 'px';
				pop.style.top  = (r.bottom + 1 + window.pageYOffset) + 'px';
				pop.style.minWidth = Math.max(200, r.width) + 'px';
			}
			
			function toggleFilterPop(colName)
			{
				var pop = document.getElementById('pop_' + colName);
				if (popOpen && popOpen !== pop) popOpen.style.display = 'none';
				if (pop.style.display === 'none')
				{
					filtrePositionne(pop);               // <-- détache du tableau AVANT l'affichage
					pop.style.display = 'block';
					popOpen = pop;
					if (pop.dataset.loaded === '1')       filtreFocus(pop);
					else if (pop.dataset.loading !== '1') filtreCharge(colName, pop);
				}
				else { pop.style.display = 'none'; popOpen = null; }
			}

			// Charge le contrôle de filtre d'une colonne UNE seule fois (1re ouverture du popover).
			function filtreCharge(colName, pop)
			{
				pop.dataset.loading = '1';
				var xhr = getXhr();
				xhr.onreadystatechange = function ()
				{
					if (xhr.readyState == 4)
					{
						pop.dataset.loaded = '1';
						delete pop.dataset.loading;
						pop.querySelector('.filterZone').innerHTML = xhr.responseText;
						filtreFocus(pop);
					}
				};
				xhr.open('GET', 'Trt_FilterInput.jsp?nomTable=' + encodeURIComponent(nomTableJs) + '&nomSchema=' + encodeURIComponent(nomSchemaJs)+ '&col=' + encodeURIComponent(colName)+ '&curVal=' + encodeURIComponent(pop.dataset.curval || ''), true);
				xhr.send(null);
			}		

            function closeFilterPop()
            {
                if (popOpen) { popOpen.style.display = 'none'; popOpen = null; }
            }

            jQuery(document).on('click', function(e)
            {
                if (popOpen && !popOpen.contains(e.target) && !jQuery(e.target).closest('.thFilterIcon').length)
                {
                    popOpen.style.display = 'none';
                    popOpen = null;
                }
            });

            function filterEnterKey(el, ev)
            {
                if (ev.key === 'Enter')
                {
                    if (ev.preventDefault) ev.preventDefault();
                    applyOneFilter(el.name, el.value.trim());
                    return false;
                }
                if (ev.key === 'Escape') closeFilterPop();
                return true;
            }

            function applyFilterCol(el)
			{
				var pop = el.parentNode.parentNode;
				var inp = pop.querySelector('input.filterInp, input.filterDate, select.filterSel');
				if (!inp) return;   // contrôle pas encore chargé : ne rien casser
				applyOneFilter(inp.name, inp.value.trim());
			}

            function clearFilterCol(colName)
            {
                applyOneFilter(colName, "");
            }
			
			// Focus d'un contrôle de filtre sans faire défiler le tableau (overflow:hidden = scroll silencieux)
			function filtreFocus(pop)
			{
				var inp = pop.querySelector('.filterZone input, .filterZone select');
				if (!inp) return;
				try { inp.focus({ preventScroll: true }); } catch (e) { inp.focus(); }
				var t = document.getElementById('table1');
				if (t) { t.scrollTop = 0; t.scrollLeft = 0; }
			}

            // Reconstruit l'URL en conservant les filtres existants SAUF celui modifié, repart à la page 1.
            // Propage directory, nomSchema, frame, div, channel, idWindow et dispMode (sinon perdus après filtrage).
            function applyOneFilter(colName, val)
			{
				var url = "Ecr_Formulaire.jsp?directory=" + encodeURIComponent(directoryJs)+ "&nomTable=" + encodeURIComponent(nomTableJs)
				<% if (!nomSchema.isEmpty()) {%> + "&nomSchema=" + encodeURIComponent("<%=outilsDivers.escapeJs(nomSchema)%>") <%}%>
				<% if (frame == 1) { %> + "&frame=1"<%}%>
				<% if (div == 1) { %> + "&div=1" <%}%>
				<% if (!channel.isEmpty()) {%> + "&channel=" + encodeURIComponent("<%=outilsDivers.escapeJs(channel)%>")<%}%>
				<% if (!idWindow.isEmpty()) {%> + "&idWindow=" + encodeURIComponent("<%=outilsDivers.escapeJs(idWindow)%>")<%}%>
				<% if (modeCarte) { %> + "&dispMode=card"<%}%>  + "&action=filtre&numPage=1";
				url += viaParamsJs;
				var done = {};
				var pops = document.querySelectorAll('.filterPop');
				for (var i = 0; i < pops.length; i++)
				{
					var pop = pops[i];
					var n = pop.id.substring(4);
					var inp = pop.querySelector('.filterZone input, .filterZone select');   // <-- ici
					var v = (n === colName) ? val : (inp ? inp.value.trim() : (pop.dataset.curval || ''));
					if (!done[n] && v !== "") { url += "&" + encodeURIComponent(n) + "=" + encodeURIComponent(v); done[n] = true; }
				}
				document.location = url;
			}
            </script>
            </head>

            <body<% if (session.getAttribute("Env") != null) {%> class="bodyStyle<%=outilsDivers.escapeHtml(session.getAttribute("Env"))%>"<%}%> >

            <% if (div == 0)
            {%>
                <div id="ecranAttente">
                    <div class="diSpinner"></div>
                    Chargement des donn&#233;es...
                </div>
                <% out.flush(); response.flushBuffer(); %>   <%/* force l affichage immediat du spinner pendant la requete SQL */%>
            <%} %>

            <div id="filter" style="display:none"></div>
            <% if ((!typeObjet.equals("VIEW")) && (frame == 0) && (div == 0))
            {
                String contextPath = "/" + directory + "/Ecr_Menu.jsp";%>
                <jsp:include page="<%=contextPath%>"></jsp:include>
            <%} %>
            <div id="divFormulaire" style="position:absolute;"></div>
            <div id="divUtilisation" style="position:absolute;"></div>
            <div id="traitement" style="position:absolute;"></div>
            <div id="detailChamps" style="position:absolute;display:none"></div>
            <div id="detailHtml" style="position:absolute;display:none"></div>
            <div id="divParamTable" style="position:absolute;display:none"></div>
			
			<% if (!modeCarte && typeObjet.equals("TABLE") && !colEdit.isEmpty() && div == 0) 
			{%>
				<div id="batchBar" style="margin:4px 0;padding:6px;background:#f8fafc;border:1px solid #d5e3f0;">
					<button type="button" id="batchToggle" class="buttonStyle2" onclick="toggleBatchMode()">Activer l’édition groupée</button>
					<button type="button" id="batchSave" class="buttonStyle2" onclick="saveBatch()" disabled>Enregistrer</button>
					<button type="button" id="batchCancel" class="buttonStyle2" onclick="cancelBatch()" disabled>Annuler</button>
					<span id="batchStatus" style="margin-left:8px;"></span>
				</div>
			<%}%>

            <% if (!idWindow.isEmpty())
            {%>
                <a href="javascript:clearWindow('<%=outilsDivers.escapeHtml(idWindow)%>')"><img src="/<%=webApp%>/Commun/Img/closeWindBlue-20.png" style="float:right"/></a>
                <u><strong><%=outilsDivers.escapeHtml(descTable)%></strong></u><br/>
            <%}

            /*====================================================================================================================================================================================
               9. Exécution et rendu (tableau ou étiquettes)
             ====================================================================================================================================================================================*/
            try
            (
                Statement st = con.createStatement(ResultSet.TYPE_SCROLL_INSENSITIVE, ResultSet.CONCUR_READ_ONLY);
                 ResultSet rs = st.executeQuery(sqlTable);
            )
            {
                ResultSetMetaData rsmd = rs.getMetaData();
                rs.last();
                int rows = rs.getRow();
                rs.beforeFirst();
                boolean hasNextPage = (rows >= nbRowsByPage);

                // Associe aux champs supplémentaires le n° de colonne "clé étrangère associée"
                // (positions traduites : colPosLink pointe vers l ordre PHYSIQUE, colLink vers l ordre AFFICHÉ)
                int[] colLink = new int[rsmd.getColumnCount()];
                for (int iSuppl = 0; iSuppl < rsmd.getColumnCount(); iSuppl++)
                {
                    colLink[iSuppl] = -1;
                    for (int indSup = 0; indSup < colLabelSup.length; indSup++)
                    {
                        if (colLabelSup[indSup].equals(rsmd.getColumnName(iSuppl + 1)))										
                        {
                            int oldPos = parseIntSafe(colPosLink[indSup], -1);
                            if (oldPos >= 0 && oldPos < colonnesMeta.size())
                            {
                                Integer np = posNew.get(colonnesMeta.get(oldPos).name);
                                colLink[iSuppl] = (np != null) ? np.intValue() : oldPos;
                            }
                            else colLink[iSuppl] = oldPos;
                            break;
                        }
                    }
                }%>

                <% if ((frame == 0) && (div == 0))
                {%>
                    <div class="bandeau1" align="center">
                        <div class="toolbar">
                            <div class="action-btn"><a href="Ecr_Formulaire.jsp?directory=<%=directory%>&nomTable=<%=outilsDivers.escapeHtml(nomTable)%>&action=filtre<%=paramFiltreEncoded%>&numPage=<%=numPage%><%= modeCarte ? "&dispMode=card" : ""%>"><span class="icon refresh">↻</span>Actualiser</a></div>
                            <div class="action-btn"><a href="javascript:exportCsv('refObjet=<%=outilsDivers.escapeHtml(nomTable)%>&action=filtre<%=outilsDivers.escapeHtml(paramFiltre)%>&directory=<%=directory%>')"><span class="icon export">⬆</span>Export CSV</a></div>
                            <% if (typeObjet.equals("TABLE")) { %><div class="action-btn"><a href="javascript:importCsv('nomTable=<%=outilsDivers.escapeHtml(nomTable)%>')"><span class="icon import">⬇</span>Import CSV</a></div><% } %>
                            <% if (!modeCarte) { %>
                            <div class="action-btn"><a href="javascript:htmlTableToPDF('table1','<%=outilsDivers.escapeHtml(nomTable)%>','<%=outilsDivers.escapeHtml(descTable)%>')"><span class="icon pdf">📄</span>PDF</a></div>
                            <div class="action-btn"><a href="javascript:window.print()"><span class="icon print">🖨</span>Imprimer</a></div>
                            <% } %>
                            <div class="separator"></div>
                            <div class="action-btn" onclick="toggleSearchBar()"><span class="icon search">🔍</span>Rechercher</div>
                            <div id="searchBar" style="display:none;padding:5px;"><input type="text" id="searchInput" placeholder="🔍 Rechercher dans le tableau..." onkeyup="searchTable('table1')" style="width:300px;"></div>
                            <div class="action-btn <%= !paramFiltre.isEmpty() ? "filter-on" : "" %>"><a href="javascript:FormulaireFiltre('directory=<%=directory%>&nomTable=<%=outilsDivers.escapeHtml(nomTable)%>&action=filtre<%=outilsDivers.escapeHtml(paramFiltre)%>','<%=outilsDivers.escapeHtml(filtreType)%>')"><span class="icon <%= paramFiltre.isEmpty() ? "filter" : "filterOn" %>">⚲</span>Filtrer</a></div>
                            <div class="action-btn"><a style="cursor:pointer;" onclick="javascript:TbleFiltre(event,'Ecr_Formulaire.jsp','<%=outilsDivers.escapeHtml(nomTable)%>','<%=outilsDivers.escapeHtml(paramFiltre.replace("&",";"))%>','<%=directory%>')"><span class="icon favorite">★</span>Favoris</a></div>
                            <% if (nomFiltre.isEmpty()) { %>
                                <div class="action-btn"><a href="javascript:ajoutFiltre('Ecr_Formulaire.jsp','<%=outilsDivers.escapeHtml(nomTable)%>','<%=outilsDivers.escapeHtml(paramFiltre.replace("&",";"))%>')" id="linkAjoutFiltre"><span class="icon favorite-add">☆+</span>Ajouter</a></div>
                            <% } %>
                            <div class="separator"></div>
                            <% /* Bascule Tableau / Étiquettes (nomSchema propagé) */ %>
                            <div class="action-btn"><a href="Ecr_Formulaire.jsp?directory=<%=directory%>&nomTable=<%=outilsDivers.escapeHtml(nomTable)%>&action=filtre<%=paramFiltreEncoded%>&numPage=<%=numPage%><%= nomSchema.isEmpty() ? "" : "&nomSchema=" + outilsDivers.escapeHtml(nomSchema)%>&dispMode=<%= modeCarte ? "table" : "card" %>"><span class="icon"><%= modeCarte ? "▤" : "▦" %></span><%= modeCarte ? "Tableau" : "Étiquettes" %></a></div>
                            <div class="action-btn"><a style="cursor:pointer;" onclick="javascript:TbleViewFctChart(event,'Ecr_Formulaire.jsp','<%=outilsDivers.escapeHtml(nomTable)%>','<%=outilsDivers.escapeHtml(paramFiltre.replace("&",";"))%>');"><span class="icon views">⧉</span>Actions &amp; vues</a></div>
                            <%// Mode pivot si disponible
                            boolean pivotDispo = false;
                            try
                            (
                                Statement stPivot = con.createStatement();
                                ResultSet rsPivot = stPivot.executeQuery("select osql_presentation from adx_objetsql where osql_name='" + nomTableSql + "' and osql_presentation like '%pivot%' ");
                            )
                            {	 pivotDispo = rsPivot.next();	}
                            if (pivotDispo) { %><div class="action-btn"><a href="Ecr_FormulairePivot.jsp?directory=<%=directory%>&nomTable=<%=outilsDivers.escapeHtml(nomTable)%>&action=filtre<%=paramFiltreEncoded%>"><span class="icon pivot">⇆</span>Pivot</a></div><% } %>
                        </div>

                        <div class="toolbar-title">
                            <%=outilsDivers.escapeHtml(descTable)%>
                            <span data-type="helpUser" style="font-size:30px;padding-top:3px;margin-top:3px;vertical-align:top;" data-aide_key="<%=outilsDivers.escapeHtml(nomTable)%>"></span>
                            &nbsp;&nbsp;&nbsp;<span style="font-size:30px;padding-top:3px;margin-top:3px;vertical-align:top;" id="SpanWhait"></span>
                        </div>

                        <!-- Pages préc/suiv -->
                        <div class="toolbar-nav">
                            <% if (numPage > 1) {%><input type="button" data-tooltipleft="Page précédente" class="buttonStyle2" name="prec" value=" ❮ " style="position:relative;top:30%;" onclick="document.location='Ecr_Formulaire.jsp?directory=<%=directory%>&nomTable=<%=outilsDivers.escapeHtml(nomTable)%>&action=filtre<%=paramFiltreEncoded%>&numPage=<%=(numPage-1)%><%= modeCarte ? "&dispMode=card" : ""%>'"/><%}%>
                            <% if (hasNextPage) {%><input type="button" data-tooltipleft="Page suivante"   class="buttonStyle2" name="suiv" value=" ❯ " style="position:relative;top:30%;" onclick="document.location='Ecr_Formulaire.jsp?directory=<%=directory%>&nomTable=<%=outilsDivers.escapeHtml(nomTable)%>&action=filtre<%=paramFiltreEncoded%>&numPage=<%=(numPage+1)%><%= modeCarte ? "&dispMode=card" : ""%>'"/><%}%>
                            <span style="margin-left:10px;"><%=(numPage - 1) * nbRowsByPage + rows%> ligne(s)<%= hasNextPage ? "+" : ""%></span>
                        </div>
                    </div>
                <%}%>

                <% if (debug == 1)
                {%>
                    <br/>
                    <div style="min-width:1200px; float:left;margin:20px;display:flex; align-items:flex-start; gap:10px;">
                        <button onclick="copyToClipboard('Sql<%=outilsDivers.escapeHtml(nomTable)%>');"><img src="/<%=webApp%>/Commun/Img/copie-16.png" data-tooltipright="Copie Sql <%=outilsDivers.escapeHtml(nomTable)%>"/></button>
                        <label class="labelStyle8" id="Sql<%=outilsDivers.escapeHtml(nomTable)%>"><%=outilsDivers.formatSqlToHtml(sqlTable)%></label>
                    </div>
                <%}%>

                <br/>

                <%
                int numColDisp = 0;
                if (modeCarte) { %><div class="cartesGrid" id="table1"><% if (rows == 0) { %><div class="cartesVide">Aucune ligne</div><% } %><% } %>
                else
                {%>
                    <table id="table1" <% if (div == 0) { %>class="tableStyle1"<% } else { %>class="tableStyle2"<% } %><% if (refObjet.equals("adx_applparam")) { %> data-lastmod="true"<% } %>>
                        <!-- Entête de tableau -->
                    <thead id="thead1">
                    <tr>
                    <% if (div == 0)
                    {
                        if (typeObjet.equals("TABLE"))
                        {%>
                            <th <% if (frame == 1) { %>style="min-width:92px"<% } else { %>style="min-width:74px"<% } %>>
                            <a href="javascript:FormulaireSaisie('&directory=<%=directory%>&nomTable=<%=outilsDivers.escapeHtml(nomTable)%>&action=insert<%=paramFiltreEncoded%>')"><img src="/<%=webApp%>/Commun/Img/addFile40.png" border="0" data-tooltipright="Cr&eacute;ation d'une Nouvelle Ligne"/></a>
                            <% if (frame == 1) {%><a href="Ecr_Formulaire.jsp?nomTable=<%=outilsDivers.escapeHtml(nomTable)%>&directory=<%=directory%>&action=filtre<%=paramFiltreEncoded%>&numPage=<%=numPage%>&frame=1"><img src="/<%=webApp%>/Commun/Img/refresh-32.png" border="0" data-tooltipright="Recharge les données"/></a><%}
                            else {%><a style="cursor:pointer;" onclick="javascript:TbleDisp(event,'<%=outilsDivers.escapeHtml(refPage)%>','<%=outilsDivers.escapeHtml(refObjet)%>','<%=outilsDivers.escapeHtml(urlColDisp)%>')"><img src="/<%=webApp%>/Commun/Img/param4-24.png" border="0" data-tooltipright="Choix des colonnes à afficher"/></a><%}%>
                            </th>
                        <%}
                        else
                        {%>
                            <th style="min-width:74px"><a style="cursor:pointer;" onclick="javascript:TbleDisp(event,'<%=outilsDivers.escapeHtml(refPage)%>','<%=outilsDivers.escapeHtml(refObjet)%>','<%=outilsDivers.escapeHtml(urlColDisp)%>')"><img src="/<%=webApp%>/Commun/Img/param4-24.png" border="0" data-tooltipright="Choix des colonnes à afficher"/></a></th>
                        <%}%>
                    <%}%>

                    <%for (int j = 0; j < colonnes.size(); j++)
                    {
                        Colonne c = colonnes.get(j);
                        if (!c.disp) continue;
                        numColDisp++;%>
                        <th>
                            <% if (c.hasFk()) {%><a href="Ecr_Formulaire.jsp?nomTable=<%=outilsDivers.escapeHtml(c.fk.pkTable)%>&directory=<%=directory%>" target="_blank" style="cursor:pointer;"><% } %>
                            <span<% if (c.style != null) { %> style="<%=outilsDivers.escapeHtml(c.style)%>;cursor:pointer;"<% } else if (c.hasFk()) { %> style="cursor:pointer;"<% } %>>
                            <% if (c.pk) { %><font size="1">🔑&nbsp;</font><% } %>
                            <% if ((c.pk) && (c.style == null)) { %><font style="color:teal"><i><% } %><%=outilsDivers.escapeHtml(c.comment)%><% if ((c.pk) && (c.style == null)) { %></i></font><% } %>
                            <% if (c.hasFk()) { %><span style="color:white;">↗</span><% } %>
                            <% if (debug == 1) { %><br/><font class="pStyleChps"><i><%=outilsDivers.escapeHtml(c.name)%> (<%=outilsDivers.escapeHtml(c.type)%>)</i></font><% } %>
                            </span>
                            <% if (c.hasFk()) { %></a><% } %>
                            <span data-type="helpUser" data-aide_key="<%=outilsDivers.escapeHtml(nomTable)%>.<%=outilsDivers.escapeHtml(c.name)%>" data-aide_event="onSurvol" data-displayDiv="data-tooltipbottom"></span>
                        </th>
                        <% for (int iSuppl = 0; iSuppl < rsmd.getColumnCount(); iSuppl++)
                        {
                            if (colLink[iSuppl] == j) { numColDisp++; %><th><font style="color:darkmagenta"><i><br/><%=outilsDivers.escapeHtml(rsmd.getColumnName(iSuppl + 1))%></i></font></th><% }
                        }%>
                    }%>
                    </tr>

                    <% if (div == 0) 
                    {%>
                        <tr class="filterRow">
                            <th></th>
                            <% for (int j = 0; j < colonnes.size(); j++)
                            {
                                Colonne c = colonnes.get(j);
                                if (!c.disp) continue;
                                String curF = request.getParameter(c.name) == null ? "" : request.getParameter(c.name).trim();
                                boolean filtreActif = !curF.isEmpty();
                                String curFiltreHtml = outilsDivers.escapeHtml(curF); %>
                                <th class="filterCell">
                                    <% if (filtreActif) {%><span class="thFilterChip" title="Filtre actif : <%=curFiltreHtml%> - clic pour modifier"  onclick="event.stopPropagation(); toggleFilterPop('<%=outilsDivers.escapeJs(c.name)%>');">⚑ <%=curFiltreHtml%></span><%}
                                    else {%><span class="thFilterIcon"  title="Filtrer <%=outilsDivers.escapeHtml(c.comment)%>"  onclick="event.stopPropagation(); toggleFilterPop('<%=outilsDivers.escapeJs(c.name)%>');">⚲</span><%}%>

                                    <div class="filterPop" id="pop_<%=outilsDivers.escapeHtml(c.name)%>" style="display:none" data-loaded="0" data-curval="<%=curFiltreHtml%>">
										<div class="filterZone"></div>
										<div class="filterBtns">
											<input type="button" class="buttonStyle2" value="✔" title="Appliquer le filtre" onclick="applyFilterCol(this)"/>
											<% if (filtreActif) { %><input type="button" class="buttonStyle2" value="✕" title="Effacer ce filtre" onclick="clearFilterCol('<%=outilsDivers.escapeJs(c.name)%>')"/><% } %>
										</div>
									</div>
                                </th>
                                <% for (int iSuppl = 0; iSuppl < rsmd.getColumnCount(); iSuppl++) {if (colLink[iSuppl] == j) { %><th></th><%}}%>
                            <% } %>
                        </tr>
                    <%}%>
                    </thead>

                    <tbody id="tbody1">
                <%}%>

                <%int li = 0;
                while (rs.next())
                {
                    li++;
                    try
                    {
                        // couleur de ligne + statut "périmé"
                        boolean perime = false;
                        if ((!nomColStatut.isEmpty()) && (rs.getString(nomColStatut) != null))
                        {
                            try { if (rs.getBoolean(nomColStatut) == false) perime = true; }
                            catch (Exception er) { try { if (rs.getInt(nomColStatut) == 0) perime = true; } catch (Exception er2) {} }
                        }
                        String coul = perime ? "#E8E8E8" : ((li % 2 == 0) ? "#EEF4FB" : "white");

                        // paramètres de la ligne (clé primaire) + libellé descriptif
                        String urlParam = "";
                        String libData = "";
                        if ((!nomColDesc.isEmpty()) && (rs.getString(nomColDesc) != null)) libData = rs.getString(nomColDesc);
                        else if ((!nomColLib.isEmpty()) && (rs.getString(nomColLib) != null)) libData = rs.getString(nomColLib);
                       // for (int j = 0; j < colonnes.size(); j++) if (colonnes.get(j).pk) urlParam += "&" + colonnes.get(j).name + "=" + rs.getString(colonnes.get(j).idx);
						
						JsonObjectBuilder pkJsonBuilder = Json.createObjectBuilder();
						for (int j = 0; j < colonnes.size(); j++)
						{
							Colonne pkCol = colonnes.get(j); if (!pkCol.pk) continue;
							String pkValue = rs.getString(pkCol.idx);
							urlParam += "&" + pkCol.name + "=" + pkValue;
							if (pkValue == null) pkJsonBuilder.addNull(pkCol.name); else pkJsonBuilder.add(pkCol.name, pkValue);
						}
						String pkJson = pkJsonBuilder.build().toString();
						
                        if (modeCarte) { out.print(renderCarte(nomTable, colonnes, rs, perime, ctx, nomColDesc, nomColLib, li, urlParam, editOptionsMap)); continue; }%>

                        <tr id="tr<%=li%>" bgcolor="<%=coul%>" class="<%= perime ? "rowPerime" : "" %>" data-coul="<%=coul%>" data-pk-json="<%=outilsDivers.escapeHtml(pkJson)%>">
                        <%  if (div == 0)
                        {
                            if (typeObjet.equals("TABLE"))
                            {%>
                                <td <% if (frame == 1) { %>style="min-width:90px"<% } else { %>style="min-width:72px"<% } %>>
                                <% if (frame == 1) { %><input type="checkbox" name="ck<%=li%>" id="ck<%=li%>" onclick="javascript:displayAction()"/><% } %>
                                <%=displayLineMenu(li, nomTable, urlParam, libData) %>
                                </td>
                            <%}
                            else
                            {%>
                                <td style="min-width:56px">
                                <img src="/<%=webApp%>/Commun/Img/b_edit.png" style="filter: saturate(10%);" border="0"/>
                                <img src="/<%=webApp%>/Commun/Img/supprimer.png" style="filter: saturate(10%);" border="0"/>
                                <img src="/<%=webApp%>/Commun/Img/copie-16.png" style="filter: saturate(10%);" border="0"/>
                                </td>
                            <%}%>
                        }%>

                        <%
                        for (int i = 0; i < colonnes.size(); i++)
                        {
                            Colonne c = colonnes.get(i);
                            if (!c.disp) continue;
                            // édition en ligne (options pré-calculées dans editOptionsMap)
                            boolean editable = editOptionsMap.containsKey(c.name);
                            String editOpt = editable ? editOptionsMap.get(c.name) : "";
                            out.print(displayCell(c, rs, c.idx, perime, ctx, editable, editOpt, urlParam));
                            for (int iSuppl = 0; iSuppl < rsmd.getColumnCount(); iSuppl++)
                            {
                                if (colLink[iSuppl] == i) { %><td><%=outilsDivers.escapeHtml(rs.getString(iSuppl + 1))%></td><% }
                            }
                        } %>
                        </tr>
                    <%}
                    catch (Exception er) {%><%=er.getMessage()%><%}
                }%>

                <% if (modeCarte) { %></div><% } else { %></tbody>
                <% if (frame == 1)
                {%>
                    <tfoot><tr>
                        <th align="left" colspan="<%=(numColDisp + 1)%>">
                            <input type="checkbox" id="ckCheckAll" onclick="javascript:checkAll(this,'ck')"/>Tout Sélectionner &nbsp;&nbsp;&nbsp;
                            <a href="javascript:dropChecked()" id="dropChecked"><img src="/<%=webApp%>/Commun/Img/delete.png" border="0"/></a>
                        </th>
                    </tr></tfoot>
                <%}%>
                </table>
                <% } %>
            <%}
            catch (Exception er)
            {%>
                <br/><span class="errGlobal">Une erreur est survenue lors de l'affichage des données <%=er.getMessage()%></span>
                <% if (debug == 1) { %><br/><font color='crimson'><%=outilsDivers.formatSqlToHtml(sqlTable)%></font><% } %>
            <%}%>

            <script type="text/javascript">
                <%/* masque l ecran d attente : s execute des que le rendu serveur est termine, meme en cas d erreur SQL */%>
                try { var ea = document.getElementById('ecranAttente'); if (ea) ea.style.display = 'none'; } catch(e) { console.error(e); }

                <% if (!modeCarte) { %>setTri('table1');<% } %>
                window.addEventListener('DOMContentLoaded', function(){ if (modeCarteJs) return; try { adapteTable('table1'); } catch(e) { console.error(e); }});
                window.addEventListener('load', function()
                {
                    try { var ea = document.getElementById('ecranAttente'); if (ea) ea.style.display = 'none'; } catch(e) { console.error(e); }
                    try { setToolTip(); }   catch(e) { console.error(e); }
                    try { loadHelp(); }     catch(e) { console.error(e); }
                    <% if (!channel.isEmpty()) {%>try { sendToParent(); } catch(e) { console.error(e); }<%}%>
                });
            </script>

            <footer class="page-footer" style="float:left">
                <% if ((session.getAttribute("Env") != null) && (!session.getAttribute("Env").equals("PROD")))
                {%>
                    <label class="labelStyle7" style="float:left">
                        <font color="crimson" size="4">
                            <i>Environnement de <%=outilsDivers.escapeHtml(session.getAttribute("Env"))%>&nbsp;</i>
                            <% if (session.getAttribute("Depot") != null) { %>(<%=outilsDivers.escapeHtml(session.getAttribute("Depot"))%>)<% } %>
                        </font>
                    </label>
                    &nbsp;
                <%}%>
                <font color='lightgrey'><span><u>Version</u>: <%=outilsDivers.escapeHtml(appVersion)%>,&nbsp;<u>R&eacute;alis&eacute; par</u> Denis CHELLE <u>contact</u>: dchelle@bluetek.fr</span></font>
            </footer>

            </body>
            </html>
        <%} // fin accesOK
    } // fin authentifié
}
catch (SecurityException se) {%><span class="errGlobal">Requête refusée (paramètres invalides).<%=se.getMessage()%></span><%}
catch (Exception e){%><span class="errGlobal">Une erreur interne est survenue (réf. journal applicatif).<%=e.getMessage()%></span><%}%>
