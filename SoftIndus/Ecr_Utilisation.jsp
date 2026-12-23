<%@ page   language="java"  contentType="text/html; charset=UTF-8" pageEncoding="UTF-8" trimDirectiveWhitespaces="true" isErrorPage="true" import="javax.json.*"  import="SoftIndus.*"  import="java.net.*" import="java.io.*" import="java.sql.*" import="java.text.*" import="java.util.*" import="java.lang.String"   %>
<!DOCTYPE HTML>
<%
session.setMaxInactiveInterval(10800); //3h
response.setHeader("Pragma", "no-cache");
response.setHeader("Cache-Control", "no-cache");
response.setHeader("Content-type"," text/html; charset=utf-8");
request.setCharacterEncoding("utf-8");
response.setCharacterEncoding("utf-8");
%>	


<%
/********************************************************/
// CONNEXION Bdd
/********************************************************/
try
{%>
	<jsp:include page="Trt_ConnectionPostgress.jsp" flush="true">
	<jsp:param name="param" value=""/>
	</jsp:include> 
<%}
catch(Exception e) {%><%=e%><%}%>
		

<%		
try
{
	int debug=0;
	if (request.getParameter("debug")!=null) session.setAttribute("debug",request.getParameter("debug"));
	if (session.getAttribute("debug")!=null) debug=Integer.parseInt(session.getAttribute("debug").toString());
	
	String idWindow="divUtilisation";
	if (request.getParameter("idWindow")!=null) idWindow=request.getParameter("idWindow");
	
	int nbRowsByPage=200;
	int numPage=1;
	if (request.getParameter("numPage")!=null) numPage=Integer.parseInt(request.getParameter("numPage"));

	SimpleDateFormat s1 = new SimpleDateFormat("dd/MM/yy HH:mm:ss ", Locale.FRANCE);
	SimpleDateFormat s1a = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss ");
	SimpleDateFormat s2 = new SimpleDateFormat("dd/MM/yy", Locale.FRANCE);
	SimpleDateFormat s2a = new SimpleDateFormat("yyyy-MM-dd");
	Connection con=null;
	if (session.getAttribute("ConnectionBdd")!=null) 
	{
		con=(Connection)session.getAttribute("ConnectionBdd");
		if (request.getParameter("nomTable")!=null)
		{
			String nomColDateMAj="";
			String nomTable=request.getParameter("nomTable");
			String urlPrinc="?nomTable="+nomTable;
			String libData="";
			if (request.getParameter("libData")!=null) libData=request.getParameter("libData");

			DatabaseMetaData metadata = con.getMetaData();
			
			// DESCRIPTIF DE LA TABLE
			String descTable="";
			String typeObjet="";
			ResultSet rsTables = metadata.getTables(con.getCatalog(), null, nomTable, null);
			if (rsTables.next()) {descTable=rsTables.getString("REMARKS");typeObjet=rsTables.getString("TABLE_TYPE");}
			if (rsTables!=null) rsTables.close();
			
			// RECUPERATION CLE PRIMAIRE
			String lstKey=";";
			String valKey="";
			ResultSet rsClefs = metadata.getPrimaryKeys(con.getCatalog(),null,nomTable); 
			int nbClefs=0;
			while(rsClefs.next())
			{ 
				lstKey+=rsClefs.getString("COLUMN_NAME")+";";   
				if (request.getParameter(rsClefs.getString("COLUMN_NAME"))!=null) 
				{
					if (nbClefs>=1) valKey+=" / ";
					urlPrinc+="&"+rsClefs.getString("COLUMN_NAME")+"="+outilsDivers.percentEncode(request.getParameter(rsClefs.getString("COLUMN_NAME")));
					ResultSet rsColumns = metadata.getColumns(con.getCatalog(),null, nomTable, rsClefs.getString("COLUMN_NAME"));
					if (rsColumns.next())  valKey+= rsColumns.getString("REMARKS")+"="+request.getParameter(rsClefs.getString("COLUMN_NAME"));  
					else valKey+= rsClefs.getString("COLUMN_NAME")+"="+request.getParameter(rsClefs.getString("COLUMN_NAME"))+"   ";
					if (rsColumns!=null) rsColumns.close();
					nbClefs++;
				}	
			}
			if (rsClefs!=null) rsClefs.close();
			
			// RECUPERATION CLES ETRANGERE
			ResultSet rsFk = metadata.getExportedKeys(con.getCatalog(), null, nomTable);
			String[][] foreignKey = new String[1000][7];             //PKTABLE_NAME;FKTABLE_NAME;PKCOLUMN_NAME;FKCOLUMN_NAME;FKCOLUMN_NAME_LIB
			int nbFk=0;
			int nbCorrespKey=0;
			String oldFKTABLE_NAME="";
			ResultSet rsClefsFt=null; 
			Statement stVerifContenu=con.createStatement();
			ResultSet rsVerifContenu=null;							  
			while(rsFk.next())
			{
				String sqlTestContenu="SELECT EXISTS(SELECT 1 FROM \"" + rsFk.getString("FKTABLE_SCHEM") + "\"." + rsFk.getString("FKTABLE_NAME") + " LIMIT 1)";
				rsVerifContenu=stVerifContenu.executeQuery(sqlTestContenu);
				if (rsVerifContenu.next() && rsVerifContenu.getBoolean(1))
				{
					foreignKey[nbFk][0] = rsFk.getString("PKTABLE_NAME");
					foreignKey[nbFk][1] = rsFk.getString("FKTABLE_NAME");
					foreignKey[nbFk][2] = rsFk.getString("PKCOLUMN_NAME");
					foreignKey[nbFk][3] = rsFk.getString("FKCOLUMN_NAME");
					foreignKey[nbFk][4] = rsFk.getString("PK_NAME");
					foreignKey[nbFk][5] = rsFk.getString("FK_NAME");
					nbFk++;
					
					if (!(rsFk.getString("FKTABLE_NAME").equals(oldFKTABLE_NAME))) 
					{
						nbCorrespKey=0;
						oldFKTABLE_NAME=rsFk.getString("FKTABLE_NAME");
						rsClefsFt = metadata.getPrimaryKeys(con.getCatalog(),null,rsFk.getString("FKTABLE_NAME"));
					}
					
					rsClefsFt.beforeFirst();
					while(rsClefsFt.next())
					{
						if (rsClefsFt.getString("COLUMN_NAME").equals(rsFk.getString("FKCOLUMN_NAME"))) nbCorrespKey++;    
						if (nbCorrespKey==nbClefs)  // si la clé primaire de la table initiale est inclue dans la clé primaire de la table étrangère
						{
							ResultSet rsFkb = metadata.getExportedKeys(con.getCatalog(), null, rsFk.getString("FKTABLE_NAME"));
							while(rsFkb.next())
							{
								sqlTestContenu="SELECT EXISTS(SELECT 1 FROM \"" + rsFkb.getString("FKTABLE_SCHEM") + "\"." + rsFkb.getString("FKTABLE_NAME") + " LIMIT 1)";
								rsVerifContenu=stVerifContenu.executeQuery(sqlTestContenu);
								if (rsVerifContenu.next() && rsVerifContenu.getBoolean(1))
								{
									foreignKey[nbFk][0] = rsFkb.getString("PKTABLE_NAME");
									foreignKey[nbFk][1] = rsFkb.getString("FKTABLE_NAME");
									foreignKey[nbFk][2] = rsFkb.getString("PKCOLUMN_NAME");
									foreignKey[nbFk][3] = rsFkb.getString("FKCOLUMN_NAME");
									foreignKey[nbFk][4] = rsFkb.getString("PK_NAME");
									foreignKey[nbFk][5] = rsFkb.getString("FK_NAME");
									nbFk++;
								}
							}
							if (rsFkb!=null) rsFkb.close();
							nbCorrespKey=10000;
						}
					}
				}
			}
			if (rsFk!=null) rsFk.close();
			if (rsClefsFt!=null) rsClefsFt.close();
			stVerifContenu.close();											
			if (rsVerifContenu!=null) rsVerifContenu.close();
			
			/**********************************************************************************************************************************************************************************/
			// ---- Documents rattaches (genere), convention : objet_type = nom exact de la table (ex: gmao_machine),objet_ref = valeur de la cle primaire passee en parametre.
			/**********************************************************************************************************************************************************************************/
 
			String objetTypeDoc=nomTable.toLowerCase();
            String objetRefDoc="";
            ResultSet rsPkDoc = metadata.getPrimaryKeys(con.getCatalog(),null,nomTable);
            while(rsPkDoc.next())
            {
                String colPk=rsPkDoc.getString("COLUMN_NAME");
                if (request.getParameter(colPk)!=null)
                {
                    if (!objetRefDoc.equals("")) objetRefDoc+="/";
                    objetRefDoc+=request.getParameter(colPk);
                }
            }
            if (rsPkDoc!=null) rsPkDoc.close();
            
            boolean hasDocs=false;
            int nbDocsObjet=0;
            if (!objetRefDoc.equals(""))
            {
                try
                {
                    PreparedStatement stDoc=con.prepareStatement("select count(*) from \"ADX_INDUS\".adx_document_lien l join \"ADX_INDUS\".adx_document d on d.doc_ref=l.doc_ref where l.objet_type=? and l.objet_ref=? and d.doc_statut");
                    stDoc.setString(1,objetTypeDoc);
                    stDoc.setString(2,objetRefDoc);
                    ResultSet rsDoc=stDoc.executeQuery();
                    if (rsDoc.next()) nbDocsObjet=rsDoc.getInt(1);
                    if (rsDoc!=null) rsDoc.close();
                    stDoc.close();
                    hasDocs=(nbDocsObjet>0);
                }
                catch (Exception ed) { hasDocs=false; }   // tables ADX absentes : pas d'onglet
            }%>	
			
			<html>
				<head>
				<meta HTTP-EQUIV="PRAGMA" CONTENT="NO-CACHE"/>
				<meta HTTP-EQUIV="Cache-Control" content="no-cache"/>
				<meta HTTP-EQUIV="Expires" CONTENT="-1"/>
				<meta HTTP-EQUIV="Content-Type" content="text/html;charset=utf-8" /> 
				<meta charset="UTF-8"/>
				<link rel="stylesheet" type="text/css" href="../Css/style.css"/>
				<link rel="shortcut icon" href="../Img/fabrication-16.png"/>
				<LINK rel="stylesheet" type="text/css" href="../Css/ongletV2.css">
				<title>Interrogation Utilisations <%=descTable%>  </title>
				<link rel="shortcut icon" href="../Img/factory.png"/>
				<style>
				.vignettesParams{display:grid;grid-template-columns:repeat(auto-fill,minmax(280px,1fr));gap:10px;margin-top:10px;align-items:start; 				}
				.vignetteFamille{border:1px solid #d5e3f0;border-radius:8px;background:#f8fafc;margin:0;padding:4px 10px 8px; 				}
				.vignetteFamille legend{font-weight:bold;color:#10456a;padding:0 6px;font-size:0.95em;text-transform:capitalize; 				}
				</style>																										 
				</head>

			
				<body class="bodyStyle1" > 
				<div class="titre1" align='center' >Interrogation des Utilisa° (<%=valKey%>)  <font color='green'>"<%=libData%>"</font>  <a href="javascript:clearWindow('<%=idWindow%>')"><img src="../Img/closeWindBlue-20.png" style="float:right"/></a></div>
				
				<div id="menu-tab"><!----------------Onglets---------------------------------->
					<div id="page-wrap">
						<div class="tabs">
						<div class="tab">
						<input id="tab-0" checked="checked" name="tab-group-1" type="radio" /><label for="tab-0"><img src="..\Commun\Img\document-24.png" width=16 height=16> Fiche/ Caractéristiques</label>
						<div class="content" style="background:#1F2937;">
						<br/><br/>
						<iframe src="Ecr_DetailForeignKey.jsp<%=urlPrinc%>&frame=1" frameborder="0" width="100%" height="100%" allowfullscreen="allowfullscreen"></iframe>
						</div>
						</div>
						<% 
						String FkTable="";
						String PkColumnName="";
						String FkColumnName="";
						String descFkTable="";
						String urlForeign="";
						int incFkTable=1;
						String paramCond="or";  // or les conditions sont cumulées si clé multiple.
						if (nbClefs>1)  paramCond="and";
						
						for (int iFk=0;iFk<nbFk;iFk++)
						{
							if (!FkTable.equals(foreignKey[iFk][1]))
							{
								if (!urlForeign.equals(""))
								{%>
									<div class="tab">
									<input id="tab-<%=incFkTable%>" <% if (incFkTable==1) {%>checked="checked"<%}%>  name="tab-group-1" type="radio" /><label for="tab-<%=incFkTable%>"><%=descFkTable%></label>
									<div class="content"><iframe src="Ecr_Formulaire.jsp<%=urlForeign%>&paramCond=<%=paramCond%>&frame=1&channel=tab-<%=incFkTable%>" frameborder="0" width="100%" height="100%" allowfullscreen="allowfullscreen"></iframe></div>
									</div>
								<%}
								
								FkTable=foreignKey[iFk][1];
								urlForeign="?nomTable="+FkTable;
								
								// DESCRIPTIF DE LA TABLE LIEE
								rsTables = metadata.getTables(con.getCatalog(), null, FkTable, null);
								if (rsTables.next()) descFkTable=rsTables.getString("REMARKS");
								if (rsTables!=null) rsTables.close();
								incFkTable++;
							}
							PkColumnName=foreignKey[iFk][2];
							FkColumnName=foreignKey[iFk][3];
							if (request.getParameter(PkColumnName)!=null) urlForeign+="&"+FkColumnName+"="+outilsDivers.percentEncode(request.getParameter(PkColumnName));  /* +request.getParameter(PkColumnName).replace("[","%5B").replace("]","%5D").replace("=","%3D");*/
						}%>
						
						<%if (!urlForeign.equals(""))
						{%>
							<div class="tab">
							<input id="tab-<%=incFkTable%>"  <% if (incFkTable==1) {%>checked="checked"<%}%>  name="tab-group-1" type="radio" /><label for="tab-<%=incFkTable%>"><%=descFkTable%></label>
							<div class="content"><iframe src="Ecr_Formulaire.jsp<%=urlForeign%>&paramCond=<%=paramCond%>&frame=1&channel=tab-<%=incFkTable%>" frameborder="0" width="100%" height="100%" allowfullscreen="allowfullscreen"></iframe></div>
							</div>
						<%}%>
						
						
						<% if (!objetRefDoc.equals(""))
						{%>
							<div class="tab">
							<input id="tab-doc" name="tab-group-1" type="radio" /><label for="tab-doc">&nbsp;📁 Documents (<%=nbDocsObjet%>)</label>
							<div class="content" ><iframe src="Ecr_Documents.jsp?objet_type=<%=outilsDivers.percentEncode(objetTypeDoc)%>&objet_ref=<%=outilsDivers.percentEncode(objetRefDoc)%>&frame=1" frameborder="0" width="100%" height="100%" allowfullscreen="allowfullscreen"></iframe></div>
							</div>
						<%}%>
						
						
						<!-- Tables liées indirectement  paramétrage  via osql_position , osql_presentation et -->
						<%
						String positionCourante = "Ecr_Utilisation." + nomTable;
						String sqlDescripteurs ="select osql_name, osql_desc, osql_presentation from \"ADX_INDUS\".adx_objetsql where osql_statut and osql_position = ? order by osql_name";

						try (PreparedStatement stDesc = con.prepareStatement(sqlDescripteurs))
						{
							stDesc.setString(1, positionCourante);
							try (ResultSet rsDesc = stDesc.executeQuery())
							{
								while (rsDesc.next())
								{
									String presentation = rsDesc.getString("osql_presentation");
									if (presentation == null || presentation.trim().isEmpty()) continue;

									try (JsonReader reader = Json.createReader( new StringReader(presentation)))
									{
										JsonObject via = reader.readObject().getJsonObject("via");
										if (via == null) continue;

										String viaTable = via.getString("table");
										String viaCol = via.getString("col");
										String viaFiltreCol = via.getString("filterCol");
										String viaFiltreVal = request.getParameter(viaFiltreCol);

										if (viaFiltreVal == null) continue;

										String tableLiee = rsDesc.getString("osql_name");
										String libelleLie = rsDesc.getString("osql_desc");
										if (libelleLie == null || libelleLie.trim().isEmpty()) libelleLie = tableLiee;

										String urlLiee =
											"?nomTable=" + outilsDivers.percentEncode(tableLiee) +
											"&viaTable=" + outilsDivers.percentEncode(viaTable) +
											"&viaCol=" + outilsDivers.percentEncode(viaCol) +
											"&viaFiltreCol=" + outilsDivers.percentEncode(viaFiltreCol) +
											"&viaFiltreVal=" + outilsDivers.percentEncode(viaFiltreVal) +
											"&frame=1" +
											"&channel=tab-lien-" + incFkTable;%>
											
										<div class="tab">
											<input id="tab-lien-<%=incFkTable%>"  name="tab-group-1" type="radio"/>
											<label for="tab-lien-<%=incFkTable%>"><%=outilsDivers.escapeHtml(libelleLie)%></label>
											<div class="content"><iframe src="Ecr_Formulaire.jsp<%=urlLiee%>" frameborder="0" width="100%" height="100%"></iframe></div>
										</div>
										<%incFkTable++;
									}
									catch (Exception eDesc){application.log("Descripteur de relation invalide", eDesc);}
								}
							}
						}%>
						
						
						<div class="tab">
						<input id="tab-<%=incFkTable+1%>"   name="tab-group-1" type="radio" /><label for="tab-<%=incFkTable+1%>"><img src="..\Commun\Img\cle_outil.png" width=16 height=16>&nbsp;Traitements Divers</label>
						<div class="content"><iframe src="Ecr_TrtDivers.jsp<%=urlPrinc%>&frame=1" frameborder="0" width="100%" height="100%" allowfullscreen="allowfullscreen"></iframe></div>
						</div>
						</div>
					</div>
				</div>
				</body>
			</html>
		<%}
	}
}
catch(Exception e) {%><br/>E3)<i><%=e%></i><br/><u>StackTrace</u><br/><%e.printStackTrace(new java.io.PrintWriter(out));%> <%=e%><%}%>



