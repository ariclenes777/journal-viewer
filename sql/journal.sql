/* Journal com as linhas da mesma mensagem juntas.
   O journal grava uma mensagem longa em varias linhas com o mesmo ENTRYDATETIME.
   Esta versao junta essas linhas (pela ordem do JOURNALID) numa so ENTRY.
   Coluna nova: Linhas = quantas linhas do journal foram juntas.
   Parametros enviados pela interface: @strstartdate, @strenddate, @strtextsearch, @struser, @strarea
   Area: JOURNAL.SESSIONID -> LOGINSESSION.WORKSTATIONID -> WORKSTATION.WORKSTATIONBARCODE, agrupado pelo nome do posto.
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

-- postos e a area de cada um (tabela pequena)
SELECT w.WORKSTATIONID, w.WORKSTATIONBARCODE AS Posto,
       CASE
         WHEN w.WORKSTATIONBARCODE LIKE 'PostProcessing%'    THEN N'Post Processing'
         WHEN w.WORKSTATIONBARCODE LIKE 'MultiPurpose%'      THEN N'Multipurpose'
         WHEN w.WORKSTATIONBARCODE LIKE 'C1Processing%'      THEN N'C1 Processing'
         WHEN w.WORKSTATIONBARCODE LIKE 'BPS%Processing%'    THEN N'BPS Processing'
         WHEN w.WORKSTATIONBARCODE LIKE 'Processing%'        THEN N'Processing'
         WHEN w.WORKSTATIONBARCODE LIKE 'CITBay%'            THEN N'CIT Bay'
         WHEN w.WORKSTATIONBARCODE LIKE 'TruckBay%'          THEN N'Truck Bay'
         WHEN w.WORKSTATIONBARCODE LIKE 'LoadingBay%'        THEN N'Loading Bay'
         WHEN w.WORKSTATIONBARCODE LIKE 'PalletVault%'       THEN N'Pallet Vault'
         WHEN w.WORKSTATIONBARCODE LIKE 'PalletWorkstation%' OR w.WORKSTATIONBARCODE LIKE 'PalletTwo%' OR w.WORKSTATIONBARCODE = 'Pal' THEN N'Pallet Workstation'
         WHEN w.WORKSTATIONBARCODE IN ('CBSVault', 'buffervault') THEN N'Cofres'
         WHEN w.WORKSTATIONBARCODE LIKE 'Destruction%'       THEN N'Destruição'
         WHEN w.WORKSTATIONBARCODE IN ('Inbound', 'outbound') THEN N'Inbound / Outbound'
         WHEN w.WORKSTATIONBARCODE LIKE 'coinorderpicking%'  THEN N'Coin picking'
         ELSE N'Outro'
       END AS Area
INTO #ws
FROM WORKSTATION w;

-- sessoes de login dos postos da area escolhida (so quando ha filtro de area)
SELECT ls.LOGINSESSIONID INTO #ses
FROM LOGINSESSION ls
JOIN #ws ON #ws.WORKSTATIONID = ls.WORKSTATIONID
WHERE @strarea <> N'' AND #ws.Area = @strarea;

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
      AND (@strarea = N'' OR j.Sessionid IN (SELECT LOGINSESSIONID FROM #ses))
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
    ws.Posto,
    ISNULL(ws.Area, N'Sem posto') AS Area,
    G.BUSINESSDATE,
    G.SYSTEMDATETIME,
    G.Linhas
FROM G
LEFT JOIN team t ON t.TEAMID = G.TEAMID
LEFT JOIN OPERATOR p ON p.OPERATORID = G.OPERATORID
LEFT JOIN LOGINSESSION ls ON ls.LOGINSESSIONID = G.Sessionid
LEFT JOIN #ws ws ON ws.WORKSTATIONID = ls.WORKSTATIONID
WHERE (@strtextsearch = N'' OR G.ENTRY LIKE N'%' + @strtextsearch + N'%')
ORDER BY G.ENTRYDATETIME ASC, G.JOURNALID ASC
OPTION (RECOMPILE);
