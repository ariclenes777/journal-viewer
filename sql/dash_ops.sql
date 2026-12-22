/* Dashboard: estado operacional dos depositos do periodo e do Post Processing.
   Parametros: @d1 (inicio, inclusive), @d2 (fim, exclusivo)
   Resultado 1: contentores dos depositos do periodo - notificados, recebidos, recebidos sem CBS (TRANSPORTREFERENCE vazia)
   Resultado 2: depositos do periodo com pendencias (top 15): receção pendente ou recebidos sem CBS
   Resultado 3: Post Processing - caixas FIT (com Bag ID, unidade 8) e UNFIT, mesma regra do ecra de tracking
                (so ate 92 dias; acima disso devolve Saltado = 1) */
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

CREATE TABLE #dc (dep varchar(60), num varchar(60), tr varchar(60));
INSERT #dc (dep, num, tr)
SELECT d.DEPOSITREFERENCE, dc.CONTAINERNUMBER, LTRIM(RTRIM(ISNULL(dc.TRANSPORTREFERENCE, '')))
FROM DEPOSITCONTAINER dc
JOIN DEPOSIT d ON d.DEPOSITID = dc.DEPOSITID
WHERE d.CREATEDDATETIME >= @d1 AND d.CREATEDDATETIME < @d2
  AND d.DEPOSITSTATUS <> -1 AND dc.CONTAINERSTATUS <> -1
  AND dc.CONTAINERNUMBER IS NOT NULL;

CREATE TABLE #rec (num varchar(60) PRIMARY KEY);
INSERT #rec (num)
SELECT DISTINCT r.CONTAINERNUMBER FROM RECEIVINGCONTAINER r
WHERE r.CONTAINERNUMBER IN (SELECT num FROM #dc);

SELECT x.dep, x.num, x.tr, CASE WHEN r.num IS NULL THEN 0 ELSE 1 END AS recebido
INTO #st
FROM #dc x LEFT JOIN #rec r ON r.num = x.num;

-- 1. totais
SELECT COUNT(*) AS Notificados,
       ISNULL(SUM(recebido), 0) AS Recebidos,
       ISNULL(SUM(CASE WHEN recebido = 1 AND tr = '' THEN 1 ELSE 0 END), 0) AS RecebidosSemCbs,
       ISNULL(SUM(CASE WHEN tr <> '' THEN 1 ELSE 0 END), 0) AS ComCbs
FROM #st;

-- 2. depositos com pendencias
SELECT TOP 15 dep AS Deposito,
       COUNT(*) AS Notificados,
       SUM(recebido) AS Recebidos,
       SUM(CASE WHEN recebido = 0 THEN 1 ELSE 0 END) AS PorReceber,
       SUM(CASE WHEN recebido = 1 AND tr = '' THEN 1 ELSE 0 END) AS SemCbs
FROM #st
GROUP BY dep
HAVING SUM(CASE WHEN recebido = 0 THEN 1 ELSE 0 END) > 0
    OR SUM(CASE WHEN recebido = 1 AND tr = '' THEN 1 ELSE 0 END) > 0
ORDER BY SUM(CASE WHEN recebido = 1 AND tr = '' THEN 1 ELSE 0 END) DESC,
         SUM(CASE WHEN recebido = 0 THEN 1 ELSE 0 END) DESC, dep;

-- 3. Post Processing FIT / UNFIT
IF DATEDIFF(day, @d1, @d2) > 92
    SELECT CAST(NULL AS int) AS Caixas, CAST(NULL AS int) AS Fit, CAST(NULL AS int) AS Unfit, 1 AS Saltado;
ELSE
    SELECT COUNT(*) AS Caixas, ISNULL(SUM(fit), 0) AS Fit, COUNT(*) - ISNULL(SUM(fit), 0) AS Unfit, 0 AS Saltado
    FROM (
        SELECT ct.CONTAINERNUMBER, ct.TRACKINGSTARTDATETIME,
               MAX(CASE WHEN hiu.INVENTORYUNIT = 8 THEN 1 ELSE 0 END) AS fit
        FROM CONTAINERTRACKING ct
        JOIN TXNHEADER tx ON tx.TRANSACTIONID = ct.TRANSACTIONID
        JOIN HOLDINGITEM hi ON hi.HOLDINGID = tx.HOLDINGID
        JOIN HOLDINGITEMUNIT hiu ON hiu.INVENTORYHOLDINGID = tx.HOLDINGID
        WHERE ct.SOURCELOCATIONBARCODE = 'PostProcessing'
          AND ct.BUSINESSDATE >= @d1 AND ct.BUSINESSDATE < @d2
        GROUP BY ct.CONTAINERNUMBER, ct.TRACKINGSTARTDATETIME
    ) x;
