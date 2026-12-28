SET XACT_ABORT ON;  -- qualquer erro desfaz tudo
SET NOCOUNT ON;
-- Parametros: @orderRef VARCHAR(60) (ORDERCONFIRMATION), @note VARCHAR(30), @commit BIT
-- Igual ao apagar deposito, para levantamentos (ORDERS). O registo ORDERS fica invalidado (ORDERSTATUS = -1)
-- em vez de apagado, para manter o historico; contentores, itens e reservas sao apagados ou libertados.


---------------------------------------------------------------
-- 1. LOCALIZAR O LEVANTAMENTO
---------------------------------------------------------------
SELECT '1. LOCALIZAR O LEVANTAMENTO' AS StepMarker;

DECLARE @ordId BIGINT, @n INT, @status INT, @saiu INT = 0;

SELECT @n = COUNT(*), @ordId = MAX(ORDERID), @status = MAX(ORDERSTATUS)
FROM ORDERS
WHERE ORDERCONFIRMATION = @orderRef;

IF @n = 0
BEGIN
    RAISERROR('LEVANTAMENTO %s NAO FOI ENCONTRADO.', 16, 1, @orderRef);
    RETURN;
END;
IF @n > 1
BEGIN
    RAISERROR('HA %d LEVANTAMENTOS COM A REFERENCIA %s. APAGA-OS UM A UM PELO ID.', 16, 1, @n, @orderRef);
    RETURN;
END;
IF @status = -1
BEGIN
    RAISERROR('O LEVANTAMENTO %s JA ESTA INVALIDADO.', 16, 1, @orderRef);
    RETURN;
END;

-- ja saiu do cofre? (datas de despacho / envio, se as colunas existirem)
DECLARE @chk NVARCHAR(MAX) = N'SELECT @s = COUNT(*) FROM ORDERS WHERE ORDERID = @id AND (1 = 0'
    + CASE WHEN COL_LENGTH('ORDERS', 'DISPATCHDATE') IS NOT NULL THEN N' OR DISPATCHDATE IS NOT NULL' ELSE N'' END
    + CASE WHEN COL_LENGTH('ORDERS', 'SHIPMENTDATE') IS NOT NULL THEN N' OR SHIPMENTDATE IS NOT NULL' ELSE N'' END
    + N')';
EXEC sp_executesql @chk, N'@id BIGINT, @s INT OUTPUT', @id = @ordId, @s = @saiu OUTPUT;
IF @saiu > 0
BEGIN
    RAISERROR('O LEVANTAMENTO %s JA FOI DESPACHADO OU ENVIADO. NAO APAGO.', 16, 1, @orderRef);
    RETURN;
END;

SELECT
    'ORDER FOUND' AS CheckName,
    o.ORDERID,
    o.ORDERCONFIRMATION,
    o.ORDERSTATUS,
    ISNULL(c.NAME, CAST(o.ORDERSTATUS AS varchar(20))) AS Estado,
    o.TRANSACTIONID,
    o.CASHCENTERID
FROM ORDERS o
LEFT JOIN COMMONSTATUSLOV c ON c.GROUPID = 'ORDERS.ORDERSTATUS' AND c.STATUSID = o.ORDERSTATUS
WHERE o.ORDERID = @ordId;


---------------------------------------------------------------
-- 2. CAPTURAR CONTENTORES, MANIFESTOS E TRANSACOES
---------------------------------------------------------------
SELECT '2. CAPTURAR CONTENTORES, MANIFESTOS E TRANSACOES' AS StepMarker;

DECLARE @txnIds TABLE (ordId BIGINT, ordTxnId BIGINT, cpcId INT, manifestId BIGINT, manTxnId BIGINT, binId INT, parentBinId INT, pickTxnId BIGINT);

INSERT INTO @txnIds (ordId, ordTxnId, cpcId, manifestId, manTxnId, binId, parentBinId)
SELECT DISTINCT
    o.ORDERID, o.TRANSACTIONID, o.CASHCENTERID,
    oc.MANIFESTID, m.TRANSACTIONID,
    oc.INVENTORYCONTAINERID, ics.PARENTCONTAINERID
FROM ORDERS o
LEFT JOIN ORDERCONTAINER oc ON oc.ORDERID = o.ORDERID
LEFT JOIN MANIFEST m ON m.MANIFESTID = oc.MANIFESTID
LEFT JOIN INVENTORYCONTAINERSTATUS ics ON ics.INVENTORYCONTAINERID = oc.INVENTORYCONTAINERID AND ics.CASHCENTERID = oc.CASHCENTERID
WHERE o.ORDERID = @ordId;

UPDATE t SET pickTxnId = (SELECT TOP 1 TRANSACTIONID FROM TXNHEADER
                          WHERE TRANSACTIONTYPE = 13 AND TRANSACTIONSTATUS IN (0, 1) AND PARENTID IN (t.manTxnId, t.ordTxnId))
FROM @txnIds t;

SELECT 'CONTAINERS TO CLEAN' AS CheckName, * FROM @txnIds;

DECLARE @allTxn TABLE (txnId BIGINT PRIMARY KEY);
INSERT INTO @allTxn (txnId)
SELECT ordTxnId FROM @txnIds WHERE ordTxnId IS NOT NULL
UNION SELECT manTxnId FROM @txnIds WHERE manTxnId IS NOT NULL
UNION SELECT pickTxnId FROM @txnIds WHERE pickTxnId IS NOT NULL;


---------------------------------------------------------------
-- 3. START TRANSACTION
---------------------------------------------------------------
SELECT '3. START TRANSACTION' AS StepMarker;

BEGIN TRAN;


---------------------------------------------------------------
-- 4. INVALIDATE ORDER
---------------------------------------------------------------
SELECT '4. INVALIDATE ORDER' AS StepMarker;

UPDATE ORDERS
SET ORDERSTATUS = -1, UPDATEDBY = @note
OUTPUT 'UPDATE ORDERS' AS Action, deleted.*
WHERE ORDERID = @ordId;


---------------------------------------------------------------
-- 5. INVALIDATE ORDER SPLIT
---------------------------------------------------------------
SELECT '5. INVALIDATE ORDER SPLIT' AS StepMarker;

UPDATE ORDERSPLIT
SET PORTIONSTATUS = -1
OUTPUT 'UPDATE ORDERSPLIT' AS Action, deleted.*
WHERE ORDERID = @ordId;


---------------------------------------------------------------
-- 6. DELETE ORDER ITEM TRACKING
---------------------------------------------------------------
SELECT '6. DELETE ORDER ITEM TRACKING' AS StepMarker;

DELETE ORDERITEMTRACKING
OUTPUT 'DELETE ORDERITEMTRACKING' AS Action, deleted.*
WHERE ORDERID = @ordId;


---------------------------------------------------------------
-- 7. DELETE ORDER CONTAINER ITEMS
---------------------------------------------------------------
SELECT '7. DELETE ORDER CONTAINER ITEMS' AS StepMarker;

DELETE ORDERCONTAINERITEM
OUTPUT 'DELETE ORDERCONTAINERITEM' AS Action, deleted.*
WHERE FULFILLMENTID IN (SELECT FULFILLMENTID FROM ORDERCONTAINER WHERE ORDERID = @ordId);


---------------------------------------------------------------
-- 8. DELETE ORDER CONTAINERS
---------------------------------------------------------------
SELECT '8. DELETE ORDER CONTAINERS' AS StepMarker;

DELETE ORDERCONTAINER
OUTPUT 'DELETE ORDERCONTAINER' AS Action, deleted.*
WHERE ORDERID = @ordId;


---------------------------------------------------------------
-- 9. INVALIDATE MANIFEST (so se nao tiver outras encomendas ativas)
---------------------------------------------------------------
SELECT '9. INVALIDATE MANIFEST' AS StepMarker;

UPDATE MANIFEST
SET MANIFESTSTATUS = -1, UPDATEDBY = @note
OUTPUT 'UPDATE MANIFEST' AS Action, deleted.*
WHERE MANIFESTID IN (SELECT DISTINCT manifestId FROM @txnIds WHERE manifestId IS NOT NULL)
  AND NOT EXISTS (SELECT 1 FROM ORDERCONTAINER oc WHERE oc.MANIFESTID = MANIFEST.MANIFESTID);


---------------------------------------------------------------
-- 10. INVALIDATE RELATED TRANSACTIONS
---------------------------------------------------------------
SELECT '10. INVALIDATE RELATED TRANSACTIONS' AS StepMarker;

UPDATE TXNHEADER
SET TRANSACTIONSTATUS = -1, UPDATEDBY = @note
OUTPUT 'UPDATE TXNHEADER' AS Action, deleted.*
WHERE TRANSACTIONID IN (SELECT txnId FROM @allTxn);


---------------------------------------------------------------
-- 11. RELEASE INVENTORY CONTAINERS (libertar caixas reservadas)
---------------------------------------------------------------
SELECT '11. RELEASE INVENTORY CONTAINERS' AS StepMarker;

UPDATE ics
SET LOADCLASSTYPE = 1, RESERVEDTRANSACTIONID = NULL, CONTAINERSTATUS = 0,
    NEXTOPERATORID = NULL, NEXTTEAMID = NULL, NEXTROOMID = NULL, NEXTVAULTID = NULL,
    UPDATEDBY = @note
OUTPUT 'UPDATE INVENTORYCONTAINERSTATUS' AS Action, deleted.*
FROM INVENTORYCONTAINERSTATUS ics
INNER JOIN @txnIds t ON t.cpcId = ics.CASHCENTERID AND ics.INVENTORYCONTAINERID IN (t.binId, t.parentBinId);


---------------------------------------------------------------
-- 12. UPDATE MESSAGE EXCHANGE LOG
---------------------------------------------------------------
SELECT '12. UPDATE MESSAGE EXCHANGE LOG' AS StepMarker;

UPDATE MEL
SET MESSAGESTATUS = 40, NOTE = @note
OUTPUT 'UPDATE MESSAGEEXCHANGELOG' AS Action, deleted.*
FROM MESSAGEEXCHANGELOG MEL
WHERE MEL.MESSAGESTATUS NOT IN (10, 11)
  AND MEL.TRANSACTIONID IN (SELECT txnId FROM @allTxn);


---------------------------------------------------------------
-- 13. VALIDATION
---------------------------------------------------------------
SELECT '13. VALIDATION' AS StepMarker;

SELECT 'ORDER STATUS' AS CheckName, ORDERID, ORDERCONFIRMATION, ORDERSTATUS FROM ORDERS WHERE ORDERID = @ordId;
SELECT 'CONTAINERS REMAINING' AS CheckName, COUNT(*) AS RemainingRows FROM ORDERCONTAINER WHERE ORDERID = @ordId;


---------------------------------------------------------------
-- 14. TEST MODE
---------------------------------------------------------------
SELECT '14. TEST MODE' AS StepMarker;

IF @commit = 1 COMMIT TRAN ELSE ROLLBACK TRAN;
