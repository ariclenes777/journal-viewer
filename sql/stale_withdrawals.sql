/* Levantamentos pendentes ha mais de @days dias (so leitura).
   Pendente = levantamento nao invalidado (ORDERSTATUS >= 0) com um dos estados escolhidos (@statuses, ex.: '1,2,4').
   Sem estados escolhidos: os que nao tem data de despacho nem de envio.
   Resultado 3: levantamentos com mais de @days dias por estado, para escolher os estados na pagina.
   Data = SUBMITTEDDATETIME (ou CREATEDDATETIME / ORDERDATETIME, se nao existir).
   Parametros: @days INT, @statuses VARCHAR(200). A primeira coluna tem de ser a referencia (ORDERCONFIRMATION). */
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

DECLARE @dcol sysname =
    CASE WHEN COL_LENGTH('ORDERS', 'SUBMITTEDDATETIME') IS NOT NULL THEN 'SUBMITTEDDATETIME'
         WHEN COL_LENGTH('ORDERS', 'CREATEDDATETIME') IS NOT NULL THEN 'CREATEDDATETIME'
         WHEN COL_LENGTH('ORDERS', 'ORDERDATETIME') IS NOT NULL THEN 'ORDERDATETIME' END;
DECLARE @amt sysname =
    CASE WHEN COL_LENGTH('ORDERS', 'TOTALAMOUNT') IS NOT NULL THEN 'TOTALAMOUNT'
         WHEN COL_LENGTH('ORDERS', 'ORDERAMOUNT') IS NOT NULL THEN 'ORDERAMOUNT'
         WHEN COL_LENGTH('ORDERS', 'AMOUNT') IS NOT NULL THEN 'AMOUNT' END;
IF @dcol IS NULL BEGIN RAISERROR('ORDERS: nao encontrei a coluna de data.', 16, 1); RETURN; END;

DECLARE @out NVARCHAR(400) = N''
    + CASE WHEN COL_LENGTH('ORDERS', 'DISPATCHDATE') IS NOT NULL THEN N' AND o.DISPATCHDATE IS NULL' ELSE N'' END
    + CASE WHEN COL_LENGTH('ORDERS', 'SHIPMENTDATE') IS NOT NULL THEN N' AND o.SHIPMENTDATE IS NULL' ELSE N'' END;

DECLARE @filt NVARCHAR(500) = CASE WHEN ISNULL(@statuses, '') = '' THEN @out
    ELSE N' AND o.ORDERSTATUS IN (SELECT TRY_CAST(value AS int) FROM STRING_SPLIT(@statuses, '',''))' END;
DECLARE @dsp NVARCHAR(200) = CASE WHEN COL_LENGTH('ORDERS', 'DISPATCHDATE') IS NOT NULL THEN N'o.DISPATCHDATE' ELSE N'CAST(NULL AS datetime)' END;

DECLARE @sql NVARCHAR(MAX) = N'
SELECT TOP 500
    o.ORDERCONFIRMATION AS Pedido,
    ISNULL(c.NAME, CAST(o.ORDERSTATUS AS varchar(20))) AS Estado,
    o.' + QUOTENAME(@dcol) + N' AS DataPedido,
    DATEDIFF(day, o.' + QUOTENAME(@dcol) + N', GETDATE()) AS DiasPendente,
    (SELECT COUNT(*) FROM ORDERCONTAINER oc WHERE oc.ORDERID = o.ORDERID) AS Recipientes,
    ' + CASE WHEN @amt IS NULL THEN N'CAST(NULL AS decimal(30,4))' ELSE N'o.' + QUOTENAME(@amt) + N' / 10000.0' END + N' AS Montante,
    (SELECT COUNT(*) FROM ORDERS o2 WHERE o2.ORDERCONFIRMATION = o.ORDERCONFIRMATION) AS Duplicados,
    ' + @dsp + N' AS Despacho
FROM ORDERS o
LEFT JOIN COMMONSTATUSLOV c ON c.GROUPID = ''ORDERS.ORDERSTATUS'' AND c.STATUSID = o.ORDERSTATUS
WHERE o.ORDERSTATUS >= 0
  AND o.ORDERCONFIRMATION IS NOT NULL
  AND o.' + QUOTENAME(@dcol) + N' < DATEADD(day, -@days, CAST(GETDATE() AS date))' + @filt + N'
ORDER BY o.' + QUOTENAME(@dcol) + N' ASC;';

EXEC sp_executesql @sql, N'@days int, @statuses varchar(200)', @days = @days, @statuses = @statuses;
SELECT @dcol AS ColunaData;

-- 3. por estado (mais de @days dias, nao invalidados)
SET @sql = N'
SELECT ISNULL(c.NAME, CAST(o.ORDERSTATUS AS varchar(20))) AS Estado, o.ORDERSTATUS AS EstadoId,
       COUNT(*) AS Total,
       SUM(CASE WHEN 1 = 1' + @out + N' THEN 1 ELSE 0 END) AS SemDespacho
FROM ORDERS o
LEFT JOIN COMMONSTATUSLOV c ON c.GROUPID = ''ORDERS.ORDERSTATUS'' AND c.STATUSID = o.ORDERSTATUS
WHERE o.ORDERSTATUS >= 0 AND o.ORDERCONFIRMATION IS NOT NULL
  AND o.' + QUOTENAME(@dcol) + N' < DATEADD(day, -@days, CAST(GETDATE() AS date))
GROUP BY ISNULL(c.NAME, CAST(o.ORDERSTATUS AS varchar(20))), o.ORDERSTATUS
ORDER BY o.ORDERSTATUS;';
EXEC sp_executesql @sql, N'@days int', @days = @days;
