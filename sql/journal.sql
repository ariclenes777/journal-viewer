/* Journal com as linhas da mesma mensagem juntas.
   O journal grava uma mensagem longa em varias linhas com o mesmo ENTRYDATETIME.
   Esta versao junta essas linhas (pela ordem do JOURNALID) numa so ENTRY.
   Coluna nova: Linhas = quantas linhas do journal foram juntas.
   Parametros enviados pela interface: @strstartdate, @strenddate, @strtextsearch, @struser
   Desempenho: le a tabela JOURNAL uma so vez (STRING_AGG), em vez de uma subconsulta por mensagem. */
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

DECLARE @d1 datetime = CAST(@strstartdate AS date);
DECLARE @d2 datetime = DATEADD(DAY, 1, CAST(@strenddate AS date));

-- operadores que correspondem ao filtro de utilizador (tabela pequena, filtrada antes)
SELECT p.OPERATORID INTO #op FROM OPERATOR p
WHERE @struser <> N''
  AND ( CAST(p.OPERATORID AS nvarchar(50)) = @struser
       OR LTRIM(RTRIM(CONCAT(p.FIRSTNAME, ' ', p.LASTNAME))) LIKE N'%' + @struser + N'%');

WITH G AS
(
    SELECT
        j.ENTRYDATETIME,
        j.Sessionid,
        j.OPERATORID,
        j.TEAMID,
        MIN(j.JOURNALID)      AS JOURNALID,
        COUNT(*)              AS Linhas,
        MIN(j.BUSINESSDATE)   AS BUSINESSDATE,
        MIN(j.SYSTEMDATETIME) AS SYSTEMDATETIME,
        STRING_AGG(ISNULL(CAST(j.ENTRY AS nvarchar(max)), N''), N'') WITHIN GROUP (ORDER BY j.JOURNALID) AS ENTRY
    FROM JOURNAL j
    WHERE j.ENTRYDATETIME >= @d1
      AND j.ENTRYDATETIME <  @d2
      AND (@struser = N'' OR j.OPERATORID IN (SELECT OPERATORID FROM #op))
    GROUP BY j.ENTRYDATETIME, j.Sessionid, j.OPERATORID, j.TEAMID
)
SELECT
    G.JOURNALID,
    G.ENTRY,
    G.ENTRYDATETIME,
    G.TEAMID AS TeamID,
    t.NAME AS TeamName,
    G.OPERATORID,
    LTRIM(RTRIM(CONCAT(p.FIRSTNAME, ' ', p.LASTNAME))) AS OperatorName,
    G.Sessionid,
    G.BUSINESSDATE,
    G.SYSTEMDATETIME,
    G.Linhas
FROM G
LEFT JOIN team t ON t.TEAMID = G.TEAMID
LEFT JOIN OPERATOR p ON p.OPERATORID = G.OPERATORID
WHERE (@strtextsearch = N'' OR G.ENTRY LIKE N'%' + @strtextsearch + N'%')
ORDER BY G.ENTRYDATETIME ASC, G.JOURNALID ASC
OPTION (RECOMPILE);
