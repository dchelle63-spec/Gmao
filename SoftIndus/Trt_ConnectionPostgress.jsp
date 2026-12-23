<%@ page language="java"  contentType="text/html; charset=UTF-8"  pageEncoding="UTF-8"  import="java.sql.*"  import="java.io.*" import="javax.naming.*" import="javax.sql.*"   %>
<%
response.setHeader("Pragma", "no-cache");
response.setHeader("Cache-Control", "no-cache");
response.setHeader("Content-type"," text/html; charset=utf-8");
request.setCharacterEncoding("UTF-8");
response.setCharacterEncoding("UTF-8");

boolean newConnection=true;

if (session.getAttribute("ConnectionBdd")!=null)  	
{
	if (((java.sql.Connection)session.getAttribute("ConnectionBdd")).isClosed()==false) newConnection=false;
}

if (newConnection==true)
{
	String nomRessource="jdbc/postgres";
	InitialContext cxt = new InitialContext();
	DataSource ds =null;
	Connection c=null;
	if ( cxt == null )  
	{
		throw new Exception("Pas de Context Défini!");
	}
	else
	{
		try { ds = (DataSource) cxt.lookup( "java:/comp/env/"+nomRessource); } catch (Exception e) {%><br/>Pas de DataSource <%="java:/comp/env/"+nomRessource%>( <%=e%> )<%}
		try { c=ds.getConnection(); }  catch (Exception e) {%><br/>Pb de connection à la base ( <%=e%> )<%}

		if(c!=null) 
		{
			session.setAttribute("ConnectionBdd",c);
			Statement st=c.createStatement();
			st.executeUpdate("SET search_path TO 'ADX_INDUS'");%>
			<font color='green'>Connexion réussie !</font>
		<%}
	}
	ds=null;
}%>
