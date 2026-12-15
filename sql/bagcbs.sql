/* CBS associadas a sacos (para o ecra Consultar barcode) - SO LEITURA
   Parametro: @barcodes (um ou mais barcodes separados por virgula; a interface envia-o)
   Devolve, para cada saco, as caixas (CBS) em que foi registado no inventario e o percurso. */
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

DECLARE @codes TABLE (code varchar(60) PRIMARY KEY);
INSERT INTO @codes (code)
SELECT DISTINCT LTRIM(RTRIM(value))
FROM string_split(@barcodes, ',')
WHERE LTRIM(RTRIM(value)) <> '';

SELECT
    hiu.UNITBARCODE           AS Saco,
    ct.CONTAINERNUMBER        AS CBS,
    ct.TRACKINGSTARTDATETIME  AS DataHora,
    ct.SOURCELOCATIONBARCODE  AS Origem,
    ct.TARGETLOCATIONBARCODE  AS Destino,
    tx.OPERATORID
FROM HOLDINGITEMUNIT AS hiu
JOIN TXNHEADER AS tx
     ON tx.HOLDINGID = hiu.INVENTORYHOLDINGID
JOIN CONTAINERTRACKING AS ct
     ON ct.TRANSACTIONID = tx.TRANSACTIONID
WHERE hiu.UNITBARCODE IN (SELECT code FROM @codes)
  AND ct.CONTAINERNUMBER <> hiu.UNITBARCODE
ORDER BY hiu.UNITBARCODE, ct.TRACKINGSTARTDATETIME;
