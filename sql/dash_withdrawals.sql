/* Dashboard: levantamentos (encomendas, tabela ORDERS) no periodo.
   Parametros: @d1 (inicio, inclusive), @d2 (fim, exclusivo)
   As colunas de data e de montante sao descobertas (nomes habituais); o resultado 3 diz quais foram usadas.
   Montante / 10 000 (mesma escala do DECLAREDAMOUNT) - confirma com uma encomenda conhecida. */
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

DECLARE @dt sysname =
    CASE WHEN COL_LENGTH('ORDERS', 'CREATEDDATETIME') IS NOT NULL THEN 'CREATEDDATETIME'
         WHEN COL_LENGTH('ORDERS', 'ORDERDATETIME') IS NOT NULL THEN 'ORDERDATETIME'
         WHEN COL_LENGTH('ORDERS', 'SUBMITTEDDATETIME') IS NOT NULL THEN 'SUBMITTEDDATETIME'
         WHEN COL_LENGTH('ORDERS', 'REQUESTEDDATETIME') IS NOT NULL THEN 'REQUESTEDDATETIME'
         WHEN COL_LENGTH('ORDERS', 'DELIVERYDATE') IS NOT NULL THEN 'DELIVERYDATE' END;
DECLARE @amt sysname =
    CASE WHEN COL_LENGTH('ORDERS', 'TOTALAMOUNT') IS NOT NULL THEN 'TOTALAMOUNT'
         WHEN COL_LENGTH('ORDERS', 'ORDERAMOUNT') IS NOT NULL THEN 'ORDERAMOUNT'
         WHEN COL_LENGTH('ORDERS', 'REQUESTEDAMOUNT') IS NOT NULL THEN 'REQUESTEDAMOUNT'
         WHEN COL_LENGTH('ORDERS', 'AMOUNT') IS NOT NULL THEN 'AMOUNT' END;

IF @dt IS NULL
BEGIN
    DECLARE @cols NVARCHAR(MAX) = (SELECT STRING_AGG(COLUMN_NAME, ', ') FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_NAME = 'ORDERS');
    RAISERROR('ORDERS: nao encontrei a coluna de data. Colunas: %s', 16, 1, @cols);
    RETURN;
END;

DECLARE @amtExpr NVARCHAR(200) = CASE WHEN @amt IS NULL THEN N'CAST(NULL AS decimal(30,4))' ELSE N'o.' + QUOTENAME(@amt) END;
DECLARE @sql NVARCHAR(MAX);

-- 1. por dia (estado >= 0)
SET @sql = N'
SELECT CAST(o.' + QUOTENAME(@dt) + N' AS date) AS Dia,
       COUNT(*) AS Levantamentos,
       SUM(' + @amtExpr + N') / 10000.0 AS Montante
FROM ORDERS o
WHERE o.' + QUOTENAME(@dt) + N' >= @d1 AND o.' + QUOTENAME(@dt) + N' < @d2 AND o.ORDERSTATUS >= 0
GROUP BY CAST(o.' + QUOTENAME(@dt) + N' AS date)
ORDER BY Dia;';
EXEC sp_executesql @sql, N'@d1 datetime2, @d2 datetime2', @d1, @d2;

-- 2. por estado
SET @sql = N'
SELECT ISNULL(c.NAME, CAST(o.ORDERSTATUS AS varchar(20))) AS Estado, o.ORDERSTATUS AS EstadoId,
       COUNT(*) AS Levantamentos,
       SUM(' + @amtExpr + N') / 10000.0 AS Montante
FROM ORDERS o
LEFT JOIN COMMONSTATUSLOV c ON c.GROUPID = ''ORDERS.ORDERSTATUS'' AND c.STATUSID = o.ORDERSTATUS
WHERE o.' + QUOTENAME(@dt) + N' >= @d1 AND o.' + QUOTENAME(@dt) + N' < @d2
GROUP BY ISNULL(c.NAME, CAST(o.ORDERSTATUS AS varchar(20))), o.ORDERSTATUS
ORDER BY Levantamentos DESC;';
EXEC sp_executesql @sql, N'@d1 datetime2, @d2 datetime2', @d1, @d2;

-- 3. diagnostico: colunas usadas e colunas "AMOUNT" existentes em ORDERS
SELECT @dt AS ColunaData, @amt AS ColunaMontante,
       (SELECT STRING_AGG(COLUMN_NAME, ', ') FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_NAME = 'ORDERS' AND COLUMN_NAME LIKE '%AMOUNT%') AS ColunasAmount;
