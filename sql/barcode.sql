/* Consultar um barcode: se ja foi usado, quando entrou e os detalhes associados
   Parametro: @barcodes (um ou mais barcodes separados por virgula; a interface envia-o)
   Resultado 1: DEPOSITCONTAINER (caixas de deposito) + deposito associado
                Recebido = 1 se tem RECEIVINGID, linha em RECEIVINGCONTAINER ou ja esta no inventario; 0 = por receber
   Resultado 2: DEPOSITCONTAINERITEMUNIT (unidades dentro de caixas) + deposito associado
   Resultado 3: RECEIVINGCONTAINER (rececao: operador, referencia de reversao, cliente)
   Resultado 4: TXNCATEGORYITEM (detalhe das denominacoes)
   Nota: CONTAINERSTATUS = -1 significa registo invalidado. */
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

DECLARE @codes TABLE (code varchar(60) PRIMARY KEY);
INSERT INTO @codes (code)
SELECT DISTINCT LTRIM(RTRIM(value))
FROM string_split(@barcodes, ',')
WHERE LTRIM(RTRIM(value)) <> '';

SELECT
    dc.*,
    d.DEPOSITREFERENCE,
    d.DEPOSITSTATUS      AS DepositStatus,
    d.CREATEDDATETIME    AS DepositCreatedDateTime,
    CASE WHEN dc.RECEIVINGID IS NOT NULL
                OR EXISTS (SELECT 1 FROM RECEIVINGCONTAINER r WHERE r.CONTAINERNUMBER = dc.CONTAINERNUMBER)
                OR EXISTS (SELECT 1 FROM INVENTORYCONTAINER ic WHERE ic.CONTAINERBARCODE = dc.CONTAINERNUMBER)
           THEN 1 ELSE 0 END AS Recebido
FROM DEPOSITCONTAINER dc
LEFT JOIN DEPOSIT d ON d.DEPOSITID = dc.DEPOSITID
WHERE dc.CONTAINERNUMBER IN (SELECT code FROM @codes)
ORDER BY dc.CONTAINERNUMBER, dc.DEPOSITCONTAINERID;

SELECT
    u.*,
    d.DEPOSITREFERENCE,
    d.DEPOSITSTATUS      AS DepositStatus
FROM DEPOSITCONTAINERITEMUNIT u
LEFT JOIN DEPOSIT d ON d.DEPOSITID = u.DEPOSITID
WHERE u.CONTAINERNUMBER IN (SELECT code FROM @codes)
ORDER BY u.CONTAINERNUMBER;

SELECT rc.*
FROM RECEIVINGCONTAINER rc
WHERE rc.CONTAINERNUMBER IN (SELECT code FROM @codes)
ORDER BY rc.CONTAINERNUMBER;

SELECT t.*
FROM TXNCATEGORYITEM t
WHERE t.CONTAINERBARCODE IN (SELECT code FROM @codes)
ORDER BY t.CONTAINERBARCODE;
