/* Search Journal Tape entry
   Parametros (preenchidos pela interface):
     @strstartdate   data inicial (AAAA-MM-DD)
     @strenddate     data final, inclusive (AAAA-MM-DD)
     @strtextsearch  texto a procurar em ENTRY (vazio = todos)
     @struser        utilizador: ID exato ou parte do nome (vazio = todos)

   NAO declares estas variaveis neste ficheiro: a interface envia-as como parametros.
   (Mesmo que declares, o servidor ignora o DECLARE.)
   Para testar no SSMS, copia a query para uma janela nova e poe no topo:
   DECLARE @strstartdate varchar(11) = '2026-10-26', @strenddate varchar(11) = '2026-10-26', @strtextsearch nvarchar(120) = N'', @struser nvarchar(100) = N'';
*/
SELECT
    JOURNALID,
    ENTRY,
    ENTRYDATETIME,
    j.TEAMID AS TeamID,
    t.NAME AS TeamName,
    j.OPERATORID,
    LTRIM(RTRIM(CONCAT(p.FIRSTNAME, ' ', p.LASTNAME))) AS OperatorName,
    Sessionid,
    BUSINESSDATE,
    SYSTEMDATETIME
FROM JOURNAL j
LEFT JOIN team t ON t.TEAMID = j.TEAMID
LEFT JOIN OPERATOR p ON p.OPERATORID = j.OPERATORID
WHERE ENTRYDATETIME >= CAST(@strstartdate AS date)
  AND ENTRYDATETIME <  DATEADD(DAY, 1, CAST(@strenddate AS date))
  AND (@strtextsearch = N'' OR ENTRY LIKE N'%' + @strtextsearch + N'%')
  AND (@struser = N''
       OR CAST(j.OPERATORID AS nvarchar(50)) = @struser
       OR LTRIM(RTRIM(CONCAT(p.FIRSTNAME, ' ', p.LASTNAME))) LIKE N'%' + @struser + N'%')
ORDER BY ENTRYDATETIME ASC;
