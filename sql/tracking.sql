WITH MessageContainers AS
(
    SELECT
        JSON_VALUE(v.ValidJson, '$.stockMovementNotification.header.id') AS MessageId,
        ml.referenceId AS MessageReferenceId,
        ml.movementDateTime AS MessageMovementDateTime,
        mc.containerNumber AS MessageContainerNumber
    FROM MESSAGEEXCHANGELOG AS mlog
    CROSS APPLY
    (
        VALUES (CONVERT(nvarchar(max), CONVERT(varchar(max), mlog.messagecontent)))
    ) AS j(JsonText)
    CROSS APPLY
    (
        VALUES (CASE WHEN ISJSON(j.JsonText) = 1 THEN j.JsonText ELSE N'{}' END)
    ) AS v(ValidJson)
    CROSS APPLY OPENJSON(
        v.ValidJson,
        '$.stockMovementNotification.movementList'
    )
    WITH
    (
        referenceId nvarchar(100) '$.referenceId',
        movementDateTime nvarchar(50) '$.movementDateTime',
        movementContainerList nvarchar(max) '$.movementContainerList' AS JSON
    ) AS ml
    CROSS APPLY OPENJSON(ml.movementContainerList)
    WITH
    (
        containerNumber nvarchar(50) '$.containerNumber'
    ) AS mc
    WHERE mlog.MESSAGETYPE = '007.StockMovementNotification'
),
Tracking AS
(
    SELECT DISTINCT
        ct.TRACKINGSTARTDATETIME,
        ct.TRACKINGENDDATETIME,
        ct.CONTAINERNUMBER,
        CASE WHEN hiu.INVENTORYUNIT = 8 THEN hiu.UNITBARCODE END AS PlasticBagId,
        ct.SOURCELOCATIONBARCODE,
        ct.TARGETLOCATIONBARCODE,
        ct.LASTKNOWNLOCATION,
        tx.OPERATORID
    FROM CONTAINERTRACKING AS ct
    INNER JOIN TXNHEADER AS tx
        ON tx.TRANSACTIONID = ct.TRANSACTIONID
    INNER JOIN HOLDINGITEM AS hi
        ON hi.HOLDINGID = tx.HOLDINGID
    INNER JOIN HOLDINGITEMUNIT AS hiu
        ON hiu.INVENTORYHOLDINGID = tx.HOLDINGID
    WHERE (@src = N'' OR ct.SOURCELOCATIONBARCODE = @src)
      AND ct.BUSINESSDATE >= @d1
      AND ct.BUSINESSDATE <  @d2
)
SELECT
    t.TRACKINGSTARTDATETIME,
    t.TRACKINGENDDATETIME,
    t.CONTAINERNUMBER,
    t.PlasticBagId,
    t.SOURCELOCATIONBARCODE,
    t.TARGETLOCATIONBARCODE,
    t.LASTKNOWNLOCATION,
    t.OPERATORID,
    COALESCE(bag.MessageContainerNumber, container.MessageContainerNumber) AS MessageContainerNumber,
    COALESCE(bag.MessageId, container.MessageId) AS MessageId,
    COALESCE(bag.MessageReferenceId, container.MessageReferenceId) AS MessageReferenceId,
    COALESCE(bag.MessageMovementDateTime, container.MessageMovementDateTime) AS MessageMovementDateTime,
    CASE
        WHEN bag.MessageContainerNumber IS NOT NULL THEN 'PlasticBagId'
        WHEN container.MessageContainerNumber IS NOT NULL THEN 'ContainerNumber'
    END AS MessageMatchedOn
FROM Tracking AS t
LEFT JOIN MessageContainers AS bag
    ON bag.MessageContainerNumber = t.PlasticBagId
LEFT JOIN MessageContainers AS container
    ON bag.MessageContainerNumber IS NULL
   AND container.MessageContainerNumber = t.CONTAINERNUMBER
ORDER BY t.TRACKINGSTARTDATETIME;
