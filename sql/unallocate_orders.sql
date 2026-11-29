SET XACT_ABORT ON;  -- qualquer erro desfaz tudo
-- Parametros: @ordRef VARCHAR(255) (ORDERCONFIRMATION separadas por virgula), @commit BIT

/* this is to unallocate orders that were virtual allocated from different vaults */
declare @txnIds table (ordId bigint, ordTxnId bigint, cpcId int, manifestId bigint, manTxnId bigint, binId int, parentBinId int, pickTxnId bigint)

SELECT '1. LOCALIZAR encomendas e contentores' AS StepMarker;
insert into @txnIds(ordId, ordTxnId, cpcId, manifestId, manTxnId, binId, parentBinId)
output inserted.*
select distinct ORDERS.ORDERID, ORDERS.TRANSACTIONID, ORDERS.CASHCENTERID, ORDERCONTAINER.MANIFESTID, MANIFEST.TRANSACTIONID, ORDERCONTAINER.INVENTORYCONTAINERID, INVENTORYCONTAINERSTATUS.PARENTCONTAINERID
from ORDERS 
inner join ORDERCONTAINER on ORDERCONTAINER.ORDERID = ORDERS.ORDERID AND ORDERCONTAINERSTATUS = 2
left join MANIFEST on MANIFEST.MANIFESTID = ORDERCONTAINER.MANIFESTID
left join INVENTORYCONTAINERSTATUS on INVENTORYCONTAINERSTATUS.INVENTORYCONTAINERID= ORDERCONTAINER.INVENTORYCONTAINERID and INVENTORYCONTAINERSTATUS.CASHCENTERID= ORDERCONTAINER.CASHCENTERID
where ORDERS.ORDERCONFIRMATION in (select value from string_split(@ordRef,','))
	AND ORDERSTATUS = 4

SELECT '2. LOCALIZAR transacoes de picking' AS StepMarker;
update @txnIds set pickTxnId = (select transactionid from TXNHEADER where transactionType = 13 and TRANSACTIONSTATUS in (0,1) and PARENTID in (txnIds.manTxnId, txnIds.ordTxnId))
output inserted.*
from @txnIds txnIds 


BEGIN TRAN

SELECT 'UPDATE ORDERS (estado = 2)' AS StepMarker;
UPDATE ORDERS SET ORDERSTATUS = 2 
output deleted.*
WHERE ORDERID IN (SELECT DISTINCT ordId from @txnIds) ;

SELECT 'UPDATE ORDERSPLIT (estado = 2)' AS StepMarker;
UPDATE ORDERSPLIT SET PORTIONSTATUS = 2 
output deleted.*
WHERE ORDERID IN (SELECT DISTINCT ordId from @txnIds) ;

SELECT 'DELETE ORDERITEMTRACKING' AS StepMarker;
delete ORDERITEMTRACKING
output deleted.*
WHERE ORDERID IN (SELECT DISTINCT ordId from @txnIds) ;

SELECT 'DELETE ORDERCONTAINERITEM' AS StepMarker;
delete ORDERCONTAINERITEM
output deleted.*
WHERE FULFILLMENTID IN (SELECT FULFILLMENTID FROM ORDERCONTAINER WHERE ORDERID IN (SELECT DISTINCT ordId from @txnIds)) ;

SELECT 'DELETE ORDERCONTAINER' AS StepMarker;
delete ORDERCONTAINER
output deleted.*
WHERE ORDERID IN (SELECT DISTINCT ordId from @txnIds) ;

SELECT 'UPDATE MANIFEST (estado = -1)' AS StepMarker;
UPDATE MANIFEST SET MANIFESTSTATUS = -1 
output deleted.*
WHERE MANIFESTID IN (SELECT DISTINCT manifestId from @txnIds WHERE manifestId IS NOT NULL) ;

SELECT 'UPDATE TXNHEADER (estado = -1)' AS StepMarker;
UPDATE TXNHEADER SET TRANSACTIONSTATUS = -1 
output deleted.*
WHERE TRANSACTIONID IN (
	SELECT manTxnId from @txnIds WHERE manTxnId IS NOT NULL
	UNION SELECT pickTxnId from @txnIds WHERE pickTxnId IS NOT NULL
	) ;

SELECT 'UPDATE INVENTORYCONTAINERSTATUS (libertar caixas)' AS StepMarker;
UPDATE INVENTORYCONTAINERSTATUS set LOADCLASSTYPE = 1, RESERVEDTRANSACTIONID = null, CONTAINERSTATUS = 0	
	, NEXTOPERATORID=null, NEXTTEAMID=null, NEXTROOMID=null, NEXTVAULTID=null
output deleted.*
from INVENTORYCONTAINERSTATUS
	inner join @txnIds txnIds on txnIds.cpcId = INVENTORYCONTAINERSTATUS.CASHCENTERID 
		and INVENTORYCONTAINERSTATUS.INVENTORYCONTAINERID in (txnIds.binId, txnIds.parentBinId)

SELECT 'DELETE TRANSACTIONLOG' AS StepMarker;
delete TRANSACTIONLOG 
output deleted.*
WHERE processId > 4000
and TRANSACTIONID IN (
	SELECT manTxnId from @txnIds WHERE manTxnId IS NOT NULL
	UNION SELECT ordTxnId from @txnIds 
	UNION SELECT pickTxnId from @txnIds WHERE pickTxnId IS NOT NULL
	) ;

SELECT 'DELETE MESSAGEEXCHANGELOG (mensagens filhas)' AS StepMarker;
delete MESSAGEEXCHANGELOG 
output deleted.*
where PARENTMESSAGEEXCHANGEID in (
select MESSAGEEXCHANGEID from MESSAGEEXCHANGELOG 
WHERE TRANSACTIONID IN (
	SELECT manTxnId from @txnIds WHERE manTxnId IS NOT NULL
	UNION SELECT ordTxnId from @txnIds 
	UNION SELECT pickTxnId from @txnIds WHERE pickTxnId IS NOT NULL
	));

SELECT 'DELETE MESSAGEEXCHANGELOG (mensagens das transacoes)' AS StepMarker;
delete MESSAGEEXCHANGELOG 
output deleted.*
WHERE TRANSACTIONID IN (
	SELECT manTxnId from @txnIds WHERE manTxnId IS NOT NULL
	UNION SELECT ordTxnId from @txnIds 
	UNION SELECT pickTxnId from @txnIds WHERE pickTxnId IS NOT NULL
	);

IF @commit = 1 COMMIT TRAN ELSE ROLLBACK TRAN;
