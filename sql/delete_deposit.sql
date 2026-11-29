SET XACT_ABORT ON;  -- qualquer erro desfaz tudo
-- Parametros: @depositRef VARCHAR(30), @note VARCHAR(30), @commit BIT


---------------------------------------------------------------
-- 1. LOCALIZAR O DEPÓSITO SEM FILTRAR STATUS
---------------------------------------------------------------
SELECT '1. LOCALIZAR O DEPÓSITO SEM FILTRAR STATUS' AS StepMarker;

DECLARE @depId BIGINT;

SELECT @depId = DEPOSITID
FROM DEPOSIT
WHERE DEPOSITREFERENCE = @depositRef;

IF @depId IS NULL
BEGIN
    RAISERROR(
        'DEPÓSITO %s NÃO FOI ENCONTRADO.',
        16,
        1,
        @depositRef
    );
    RETURN;
END;

SELECT
    'DEPOSIT FOUND' AS CheckName,
    DEPOSITID,
    DEPOSITREFERENCE,
    DEPOSITSTATUS,
    NOTIFIEDBY,
    CREATEDDATETIME
FROM DEPOSIT
WHERE DEPOSITID = @depId;


---------------------------------------------------------------
-- 2. CAPTURAR TODAS AS CAIXAS DO DEPÓSITO
---------------------------------------------------------------
SELECT '2. CAPTURAR TODAS AS CAIXAS DO DEPÓSITO' AS StepMarker;

DECLARE @depContainer TABLE
(
    depositRef VARCHAR(30),
    depId BIGINT,
    dcId BIGINT,
    containerID VARCHAR(30),
    binId INT,
    depTxnId BIGINT,
    dcTxnId BIGINT,
    recId BIGINT,
    recTxnId BIGINT,
    manId BIGINT,
    manTxnId BIGINT
);

INSERT INTO @depContainer
(
    depositRef,
    depId,
    dcId,
    containerID,
    binId,
    depTxnId,
    dcTxnId,
    recId,
    recTxnId,
    manId,
    manTxnId
)
SELECT DISTINCT
    D.DEPOSITREFERENCE,
    DC.DEPOSITID,
    DC.DEPOSITCONTAINERID,
    DC.CONTAINERNUMBER,
    COALESCE(DC.INVENTORYCONTAINERID, 0),
    D.TRANSACTIONID,
    DC.TRANSACTIONID,
    COALESCE(RC.RECEIVINGID, 0),
    COALESCE(RC.TRANSACTIONID, 0),
    COALESCE(M.MANIFESTID, 0),
    COALESCE(M.TRANSACTIONID, 0)
FROM DEPOSIT D
INNER JOIN DEPOSITCONTAINER DC
    ON DC.DEPOSITID = D.DEPOSITID
LEFT JOIN RECEIVINGCONTAINER RC
    ON RC.RECEIVINGID = DC.RECEIVINGID
LEFT JOIN MANIFEST M
    ON M.MANIFESTID = RC.MANIFESTID
WHERE D.DEPOSITID = @depId;


---------------------------------------------------------------
-- 3. MOSTRAR AS CAIXAS QUE SERÃO APAGADAS
---------------------------------------------------------------
SELECT '3. MOSTRAR AS CAIXAS QUE SERÃO APAGADAS' AS StepMarker;

SELECT
    'CONTAINERS TO DELETE' AS CheckName,
    depId AS DepositID,
    dcId AS DepositContainerID,
    containerID AS ContainerNumber,
    binId AS InventoryContainerID,
    recId AS ReceivingID,
    manId AS ManifestID
FROM @depContainer
ORDER BY dcId;


---------------------------------------------------------------
-- 4. CAPTURAR HOLDINGS / INVENTORY
---------------------------------------------------------------
SELECT '4. CAPTURAR HOLDINGS / INVENTORY' AS StepMarker;

DECLARE @binData TABLE
(
    binBarcode VARCHAR(30),
    binId INT,
    holdingId INT,
    reservedTxnId BIGINT
);

INSERT INTO @binData
(
    binBarcode,
    binId,
    holdingId,
    reservedTxnId
)
SELECT DISTINCT
    BIN.CONTAINERBARCODE,
    BIN.INVENTORYCONTAINERID,
    HIU.INVENTORYHOLDINGID,
    BINSTATUS.RESERVEDTRANSACTIONID
FROM HOLDINGITEMUNIT HIU
INNER JOIN DEPOSITCONTAINERITEMUNIT DCIU
    ON DCIU.CONTAINERNUMBER = HIU.UNITBARCODE
    AND DCIU.CASHCENTERID = HIU.CASHCENTERID
LEFT JOIN INVENTORYCONTAINERSTATUS BINSTATUS
    ON BINSTATUS.HOLDINGID = HIU.INVENTORYHOLDINGID
    AND HIU.CASHCENTERID = BINSTATUS.CASHCENTERID
LEFT JOIN INVENTORYCONTAINER BIN
    ON BINSTATUS.INVENTORYCONTAINERID =
       BIN.INVENTORYCONTAINERID
WHERE DCIU.DEPOSITID = @depId;


---------------------------------------------------------------
-- 5. MOSTRAR INVENTORY ENCONTRADO
---------------------------------------------------------------
SELECT '5. MOSTRAR INVENTORY ENCONTRADO' AS StepMarker;

SELECT
    'INVENTORY TO CLEAN' AS CheckName,
    *
FROM @binData;


---------------------------------------------------------------
-- 6. START TRANSACTION
---------------------------------------------------------------
SELECT '6. START TRANSACTION' AS StepMarker;

BEGIN TRAN;


---------------------------------------------------------------
-- 7. INVALIDATE DEPOSIT
---------------------------------------------------------------
SELECT '7. INVALIDATE DEPOSIT' AS StepMarker;

UPDATE DEPOSIT
SET
    DEPOSITSTATUS = -1,
    UPDATEDBY = @note
OUTPUT
    'UPDATE DEPOSIT' AS Action,
    deleted.*
WHERE DEPOSITID = @depId;


---------------------------------------------------------------
-- 8. INVALIDATE DEPOSIT CONTAINERS
---------------------------------------------------------------
SELECT '8. INVALIDATE DEPOSIT CONTAINERS' AS StepMarker;

UPDATE DEPOSITCONTAINER
SET
    CONTAINERSTATUS = -1,
    UPDATEDBY = @note
OUTPUT
    'UPDATE DEPOSITCONTAINER' AS Action,
    deleted.*
WHERE DEPOSITID = @depId;


---------------------------------------------------------------
-- 9. INVALIDATE RECEIVING CONTAINERS
---------------------------------------------------------------
SELECT '9. INVALIDATE RECEIVING CONTAINERS' AS StepMarker;

UPDATE RECEIVINGCONTAINER
SET
    CONTAINERSTATUS = -1,
    UPDATEDBY = @note
OUTPUT
    'UPDATE RECEIVINGCONTAINER' AS Action,
    deleted.*
WHERE RECEIVINGID IN
(
    SELECT DISTINCT recId
    FROM @depContainer
    WHERE recId <> 0
);


---------------------------------------------------------------
-- 10. INVALIDATE MANIFEST
---------------------------------------------------------------
SELECT '10. INVALIDATE MANIFEST' AS StepMarker;

UPDATE MANIFEST
SET
    MANIFESTSTATUS = -1,
    UPDATEDBY = @note
OUTPUT
    'UPDATE MANIFEST' AS Action,
    deleted.*
WHERE MANIFESTID IN
(
    SELECT DISTINCT manId
    FROM @depContainer
    WHERE manId <> 0
)
AND NOT EXISTS
(
    SELECT 1
    FROM RECEIVINGCONTAINER RC
    WHERE RC.MANIFESTID = MANIFEST.MANIFESTID
      AND RC.CONTAINERSTATUS BETWEEN 0 AND 5
);


---------------------------------------------------------------
-- 11. INVALIDATE RELATED TRANSACTIONS
---------------------------------------------------------------
SELECT '11. INVALIDATE RELATED TRANSACTIONS' AS StepMarker;

UPDATE TXNHEADER
SET
    TRANSACTIONSTATUS = -1,
    UPDATEDBY = @note
OUTPUT
    'UPDATE TXNHEADER' AS Action,
    deleted.*
WHERE TRANSACTIONID IN
(
    SELECT depTxnId
    FROM @depContainer
    WHERE depTxnId IS NOT NULL

    UNION

    SELECT dcTxnId
    FROM @depContainer
    WHERE dcTxnId IS NOT NULL

    UNION

    SELECT recTxnId
    FROM @depContainer
    WHERE recTxnId IS NOT NULL

    UNION

    SELECT manTxnId
    FROM @depContainer
    WHERE manTxnId IS NOT NULL

    UNION

    SELECT reservedTxnId
    FROM @binData
    WHERE reservedTxnId IS NOT NULL
);


---------------------------------------------------------------
-- 12. DELETE HOLDING ITEM UNITS
---------------------------------------------------------------
SELECT '12. DELETE HOLDING ITEM UNITS' AS StepMarker;

DELETE HIU
OUTPUT
    'DELETE HOLDINGITEMUNIT' AS Action,
    deleted.*
FROM HOLDINGITEMUNIT HIU
WHERE HIU.INVENTORYHOLDINGID IN
(
    SELECT holdingId
    FROM @binData
)
AND HIU.UNITBARCODE IN
(
    SELECT DCIU.CONTAINERNUMBER
    FROM DEPOSITCONTAINERITEMUNIT DCIU
    WHERE DCIU.DEPOSITID = @depId
);


---------------------------------------------------------------
-- 13. DELETE HOLDING ITEMS
---------------------------------------------------------------
SELECT '13. DELETE HOLDING ITEMS' AS StepMarker;

DELETE HI
OUTPUT
    'DELETE HOLDINGITEM' AS Action,
    deleted.*
FROM HOLDINGITEM HI
WHERE HI.HOLDINGID IN
(
    SELECT holdingId
    FROM @binData
);


---------------------------------------------------------------
-- 14. ZERO INVENTORY HOLDING
---------------------------------------------------------------
SELECT '14. ZERO INVENTORY HOLDING' AS StepMarker;

UPDATE IH
SET
    AMOUNT = 0,
    QUANTITY = 0
OUTPUT
    'UPDATE INVENTORYHOLDING' AS Action,
    deleted.*
FROM INVENTORYHOLDING IH
WHERE IH.HOLDINGID IN
(
    SELECT holdingId
    FROM @binData
);


---------------------------------------------------------------
-- 15. RESET INVENTORY CONTAINER STATUS
---------------------------------------------------------------
SELECT '15. RESET INVENTORY CONTAINER STATUS' AS StepMarker;

UPDATE ICS
SET
    INVENTORYSTATUS = 0,
    CONTAINERSTATUS = 0,
    TRANSACTIONTYPE = NULL,
    BANKID = NULL,
    TOTALAMOUNT = 0,
    RESERVEDTRANSACTIONID = NULL,
    LOADCLASSTYPE = 1,
    NEXTROOMID = NULL,
    NEXTVAULTID = NULL,
    NEXTOPERATORID = NULL,
    NEXTTEAMID = NULL,
    UPDATEDBY = @note,
    PROCESSINGNOTE = NULL
OUTPUT
    'UPDATE INVENTORYCONTAINERSTATUS' AS Action,
    deleted.*
FROM INVENTORYCONTAINERSTATUS ICS
WHERE ICS.INVENTORYCONTAINERID IN
(
    SELECT DISTINCT binId
    FROM @binData
);


---------------------------------------------------------------
-- 16. INVALIDATE CONTAINER TRACKING
---------------------------------------------------------------
SELECT '16. INVALIDATE CONTAINER TRACKING' AS StepMarker;

UPDATE CT
SET
    TRACKINGSTATUS = -1,
    UPDATEDBY = @note
OUTPUT
    'UPDATE CONTAINERTRACKING' AS Action,
    deleted.*
FROM CONTAINERTRACKING CT
WHERE CT.TRACKINGSTATUS IN (0,1)
AND CT.INVENTORYCONTAINERID IN
(
    SELECT DISTINCT binId
    FROM @binData
);


---------------------------------------------------------------
-- 17. UPDATE MESSAGE EXCHANGE LOG
---------------------------------------------------------------
SELECT '17. UPDATE MESSAGE EXCHANGE LOG' AS StepMarker;

UPDATE MEL
SET
    MESSAGESTATUS = 40,
    NOTE = @note
OUTPUT
    'UPDATE MESSAGEEXCHANGELOG' AS Action,
    deleted.*
FROM MESSAGEEXCHANGELOG MEL
WHERE MEL.MESSAGESTATUS NOT IN (10,11)
AND MEL.TRANSACTIONID IN
(
    SELECT reservedTxnId
    FROM @binData
    WHERE reservedTxnId IS NOT NULL
);


---------------------------------------------------------------
-- 18. DELETE VAULT LOCATION
---------------------------------------------------------------
SELECT '18. DELETE VAULT LOCATION' AS StepMarker;

DELETE VL
OUTPUT
    'DELETE VAULTLOCATION' AS Action,
    deleted.*
FROM VAULTLOCATION VL
WHERE VL.INVENTORYCONTAINERID IN
(
    SELECT DISTINCT binId
    FROM @binData
);


---------------------------------------------------------------
-- 19. DELETE DEPOSIT CONTAINER ITEM UNIT
---------------------------------------------------------------
SELECT '19. DELETE DEPOSIT CONTAINER ITEM UNIT' AS StepMarker;

DELETE DCIU
OUTPUT
    'DELETE DEPOSITCONTAINERITEMUNIT' AS Action,
    deleted.*
FROM DEPOSITCONTAINERITEMUNIT DCIU
WHERE DCIU.DEPOSITID = @depId;


---------------------------------------------------------------
-- 20. DELETE DEPOSIT CONTAINER ITEM
---------------------------------------------------------------
SELECT '20. DELETE DEPOSIT CONTAINER ITEM' AS StepMarker;

DELETE DCI
OUTPUT
    'DELETE DEPOSITCONTAINERITEM' AS Action,
    deleted.*
FROM DEPOSITCONTAINERITEM DCI
WHERE DCI.DEPOSITCONTAINERID IN
(
    SELECT dcId
    FROM @depContainer
);


---------------------------------------------------------------
-- 21. DELETE DEPOSIT CONTAINER SEALS
---------------------------------------------------------------
SELECT '21. DELETE DEPOSIT CONTAINER SEALS' AS StepMarker;

DELETE DCS
OUTPUT
    'DELETE DEPOSITCONTAINERSEAL' AS Action,
    deleted.*
FROM DEPOSITCONTAINERSEAL DCS
WHERE DCS.DEPOSITCONTAINERID IN
(
    SELECT dcId
    FROM @depContainer
);


---------------------------------------------------------------
-- 22. CLEAR PARENT CONTAINER REFERENCES
---------------------------------------------------------------
SELECT '22. CLEAR PARENT CONTAINER REFERENCES' AS StepMarker;

UPDATE DC
SET
    PARENTCONTAINERID = NULL
OUTPUT
    'CLEAR PARENTCONTAINERID' AS Action,
    deleted.*
FROM DEPOSITCONTAINER DC
WHERE DC.PARENTCONTAINERID IN
(
    SELECT dcId
    FROM @depContainer
);


---------------------------------------------------------------
-- 23. DELETE THE ACTUAL BOX / CONTAINER RECORDS
---------------------------------------------------------------
SELECT '23. DELETE THE ACTUAL BOX / CONTAINER RECORDS' AS StepMarker;

DELETE DC
OUTPUT
    'DELETE DEPOSITCONTAINER / BOX' AS Action,
    deleted.*
FROM DEPOSITCONTAINER DC
WHERE DC.DEPOSITCONTAINERID IN
(
    SELECT dcId
    FROM @depContainer
);


---------------------------------------------------------------
-- 24. DELETE THE DEPOSIT ITSELF
---------------------------------------------------------------
SELECT '24. DELETE THE DEPOSIT ITSELF' AS StepMarker;

DELETE D
OUTPUT
    'DELETE DEPOSIT' AS Action,
    deleted.*
FROM DEPOSIT D
WHERE D.DEPOSITID = @depId;


---------------------------------------------------------------
-- 25. VALIDATION
---------------------------------------------------------------
SELECT '25. VALIDATION' AS StepMarker;

SELECT
    'DEPOSIT REMAINING' AS CheckName,
    COUNT(*) AS RemainingRows
FROM DEPOSIT
WHERE DEPOSITID = @depId;


SELECT
    'CONTAINERS REMAINING' AS CheckName,
    COUNT(*) AS RemainingRows
FROM DEPOSITCONTAINER
WHERE DEPOSITID = @depId;


SELECT
    'ITEM UNITS REMAINING' AS CheckName,
    COUNT(*) AS RemainingRows
FROM DEPOSITCONTAINERITEMUNIT
WHERE DEPOSITID = @depId;


SELECT
    'ITEMS REMAINING' AS CheckName,
    COUNT(*) AS RemainingRows
FROM DEPOSITCONTAINERITEM
WHERE DEPOSITCONTAINERID IN
(
    SELECT dcId
    FROM @depContainer
);


SELECT
    'SEALS REMAINING' AS CheckName,
    COUNT(*) AS RemainingRows
FROM DEPOSITCONTAINERSEAL
WHERE DEPOSITCONTAINERID IN
(
    SELECT dcId
    FROM @depContainer
);


---------------------------------------------------------------
-- 26. FINAL VERIFICATION BY REFERENCE
---------------------------------------------------------------
SELECT '26. FINAL VERIFICATION BY REFERENCE' AS StepMarker;

SELECT
    D.DEPOSITID,
    D.DEPOSITREFERENCE
FROM DEPOSIT D
WHERE D.DEPOSITREFERENCE = @depositRef;


SELECT
    DC.DEPOSITID,
    DC.DEPOSITCONTAINERID,
    DC.CONTAINERNUMBER,
    DC.CONTAINERSTATUS
FROM DEPOSITCONTAINER DC
WHERE DC.DEPOSITID = @depId;


---------------------------------------------------------------
-- 27. TEST MODE
---------------------------------------------------------------
SELECT '27. TEST MODE' AS StepMarker;

/*
   PRIMEIRO TESTAR:

       ROLLBACK TRAN;

   Se todos os resultados estiverem corretos,
   executar novamente e substituir por:

       COMMIT TRAN;
*/

IF @commit = 1 COMMIT TRAN ELSE ROLLBACK TRAN;
