/* Journal com as linhas da mesma mensagem juntas.
   O journal grava uma mensagem longa em varias linhas com o mesmo ENTRYDATETIME.
   Esta versao junta essas linhas (pela ordem do JOURNALID) numa so ENTRY.
   Coluna nova: Linhas = quantas linhas do journal foram juntas.
   Parametros enviados pela interface: @strstartdate, @strenddate, @strtextsearch, @struser */
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

WITH G AS
(
    SELECT
        j.ENTRYDATETIME,
        j.Sessionid,
        j.OPERATORID,
        j.TEAMID,
        MIN(j.JOURNALID)     AS JOURNALID,
        COUNT(*)             AS Linhas,
        MIN(j.BUSINESSDATE)  AS BUSINESSDATE,
        MIN(j.SYSTEMDATETIME) AS SYSTEMDATETIME
    FROM JOURNAL j
    WHERE j.ENTRYDATETIME >= CAST(@strstartdate AS date)
      AND j.ENTRYDATETIME <  DATEADD(DAY, 1, CAST(@strenddate AS date))
    GROUP BY j.ENTRYDATETIME, j.Sessionid, j.OPERATORID, j.TEAMID
),
F AS
(
    SELECT
        G.*,
        (
            SELECT x.ENTRY AS [text()]
            FROM JOURNAL x
            WHERE x.ENTRYDATETIME = G.ENTRYDATETIME
              AND (x.Sessionid  = G.Sessionid  OR (x.Sessionid  IS NULL AND G.Sessionid  IS NULL))
              AND (x.OPERATORID = G.OPERATORID OR (x.OPERATORID IS NULL AND G.OPERATORID IS NULL))
              AND (x.TEAMID     = G.TEAMID     OR (x.TEAMID     IS NULL AND G.TEAMID     IS NULL))
            ORDER BY x.JOURNALID
            FOR XML PATH(''), TYPE
        ).value('.', 'nvarchar(max)') AS ENTRY
    FROM G
)
SELECT
    F.JOURNALID,
    F.ENTRY,
    F.ENTRYDATETIME,
    F.TEAMID AS TeamID,
    t.NAME AS TeamName,
    F.OPERATORID,
    LTRIM(RTRIM(CONCAT(p.FIRSTNAME, ' ', p.LASTNAME))) AS OperatorName,
    F.Sessionid,
    F.BUSINESSDATE,
    F.SYSTEMDATETIME,
    F.Linhas
FROM F
LEFT JOIN team t ON t.TEAMID = F.TEAMID
LEFT JOIN OPERATOR p ON p.OPERATORID = F.OPERATORID
WHERE (@strtextsearch = N'' OR F.ENTRY LIKE N'%' + @strtextsearch + N'%')
  AND (@struser = N''
       OR CAST(F.OPERATORID AS nvarchar(50)) = @struser
       OR LTRIM(RTRIM(CONCAT(p.FIRSTNAME, ' ', p.LASTNAME))) LIKE N'%' + @struser + N'%')
ORDER BY F.ENTRYDATETIME ASC, F.JOURNALID ASC;
