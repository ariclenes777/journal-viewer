/* Dashboard: movimentos de stock por dia e por rota, lidos das mensagens 007.StockMovementNotification
   Parametros: @d1 (inicio, inclusive) e @d2 (fim, exclusivo) - sobre movementDateTime da mensagem
   Rota = sourceLocation.storageType -> destinationLocation.storageType (ex.: CNR -> REC, REC -> COR)
   Um movimento e contado uma vez (referenceId), mesmo que a mensagem tenha sido reenviada. */
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

WITH Msg AS
(
    SELECT CASE WHEN ISJSON(x.txt) = 1 THEN x.txt ELSE N'{}' END AS js
    FROM MESSAGEEXCHANGELOG m
    CROSS APPLY (VALUES (CONVERT(nvarchar(max), CONVERT(varchar(max), m.MESSAGECONTENT)))) AS x(txt)
    WHERE m.MESSAGETYPE = '007.StockMovementNotification'
      AND (   COALESCE(m.INITIALSENTDATETIME, m.RECEIVEDDATETIME) IS NULL
           OR (COALESCE(m.INITIALSENTDATETIME, m.RECEIVEDDATETIME) >= DATEADD(DAY, -1, @d1)
           AND COALESCE(m.INITIALSENTDATETIME, m.RECEIVEDDATETIME) <  DATEADD(DAY,  1, @d2)))
),
Mv AS
(
    SELECT
        JSON_VALUE(msg.js, '$.stockMovementNotification.header.id') AS HeaderId,
        ml.referenceId,
        TRY_CONVERT(datetime2, ml.movementDateTime)                 AS Mdt,
        ISNULL(NULLIF(ml.srcType, N''), N'(vazio)')                 AS Origem,
        ISNULL(NULLIF(ml.srcLoc,  N''), N'')                        AS OrigemLocal,
        ISNULL(NULLIF(ml.dstType, N''), N'(vazio)')                 AS Destino,
        ISNULL(NULLIF(ml.dstLoc,  N''), N'')                        AS DestinoLocal,
        ml.containers
    FROM Msg msg
    CROSS APPLY OPENJSON(msg.js, '$.stockMovementNotification.movementList')
    WITH
    (
        referenceId      nvarchar(100) '$.referenceId',
        movementDateTime nvarchar(50)  '$.movementDateTime',
        srcType          nvarchar(50)  '$.sourceLocation.storageType',
        srcLoc           nvarchar(50)  '$.sourceLocation.storageLocation',
        dstType          nvarchar(50)  '$.destinationLocation.storageType',
        dstLoc           nvarchar(50)  '$.destinationLocation.storageLocation',
        containers       nvarchar(max) '$.movementContainerList' AS JSON
    ) AS ml
)
SELECT
    CAST(mv.Mdt AS date)                 AS BusinessDate,
    mv.Origem, mv.OrigemLocal,
    mv.Destino, mv.DestinoLocal,
    COUNT(DISTINCT mv.referenceId)       AS Movimentos,
    COUNT(DISTINCT mv.HeaderId)          AS Mensagens,
    COUNT(DISTINCT c.containerNumber)    AS Contentores
FROM Mv mv
OUTER APPLY OPENJSON(mv.containers) WITH (containerNumber nvarchar(50) '$.containerNumber') AS c
WHERE mv.Mdt >= @d1 AND mv.Mdt < @d2
GROUP BY CAST(mv.Mdt AS date), mv.Origem, mv.OrigemLocal, mv.Destino, mv.DestinoLocal
ORDER BY BusinessDate, Movimentos DESC;
