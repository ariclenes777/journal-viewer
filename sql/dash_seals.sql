/* Dashboard: CBS (barcode 000801...) com selos errados.
   Regra: um selo esta errado se tiver um caracter que nao e digito (ex.: ~) ou nao tiver exatamente 16 digitos
   (ex. certo: 0000000000078157). Verifica o SEAL e o SCANNEDSEAL (quando preenchido).
   Fonte: INVENTORYCONTAINERSEAL ligada a INVENTORYCONTAINER (CONTAINERBARCODE) por INVENTORYCONTAINERID. Sem parametros. */
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

IF COL_LENGTH('INVENTORYCONTAINERSEAL', 'INVENTORYCONTAINERID') IS NULL
BEGIN
    DECLARE @cols NVARCHAR(MAX) = (SELECT STRING_AGG(COLUMN_NAME, ', ') FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_NAME = 'INVENTORYCONTAINERSEAL');
    RAISERROR('INVENTORYCONTAINERSEAL nao tem a coluna INVENTORYCONTAINERID. Colunas existentes: %s', 16, 1, @cols);
    RETURN;
END;

DECLARE @hasCc BIT = CASE WHEN COL_LENGTH('INVENTORYCONTAINERSEAL', 'CASHCENTERID') IS NOT NULL
                           AND COL_LENGTH('INVENTORYCONTAINER', 'CASHCENTERID') IS NOT NULL THEN 1 ELSE 0 END;

CREATE TABLE #s (Cbs varchar(60), Seal varchar(100), Scanned varchar(100));
CREATE TABLE #cbs (Cbs varchar(60) PRIMARY KEY);

INSERT #cbs (Cbs)
SELECT DISTINCT CAST(ic.CONTAINERBARCODE AS varchar(60)) FROM INVENTORYCONTAINER ic WHERE ic.CONTAINERBARCODE LIKE '000801%';

DECLARE @sql NVARCHAR(MAX) = N'
INSERT #s (Cbs, Seal, Scanned)
SELECT CAST(ic.CONTAINERBARCODE AS varchar(60)), CAST(s.SEAL AS varchar(100)), CAST(s.SCANNEDSEAL AS varchar(100))
FROM INVENTORYCONTAINERSEAL s
JOIN INVENTORYCONTAINER ic ON ic.INVENTORYCONTAINERID = s.INVENTORYCONTAINERID'
  + CASE WHEN @hasCc = 1 THEN N' AND ic.CASHCENTERID = s.CASHCENTERID' ELSE N'' END + N'
WHERE ic.CONTAINERBARCODE LIKE ''000801%'';';
EXEC sp_executesql @sql;

;WITH v AS
(
    SELECT Cbs, RTRIM(Seal) AS Valor FROM #s WHERE Seal IS NOT NULL
    UNION
    SELECT Cbs, RTRIM(Scanned) FROM #s WHERE Scanned IS NOT NULL
),
badVal AS
(
    SELECT Cbs, Valor,
           CASE WHEN Valor LIKE '%[^0-9]%' THEN N'Caráter especial'
                WHEN LEN(Valor) < 16 THEN N'Menos de 16 dígitos'
                ELSE N'Mais de 16 dígitos' END AS Problema
    FROM v
    WHERE Valor NOT LIKE REPLICATE('[0-9]', 16)
)
SELECT DISTINCT Cbs, Problema INTO #prob FROM badVal;

SELECT p.Cbs,
       COUNT(s.Seal) AS NumSelos,
       MIN(s.Seal) AS Selo1,
       MAX(s.Seal) AS Selo2
INTO #bad
FROM (SELECT DISTINCT Cbs FROM #prob) p
LEFT JOIN #s s ON s.Cbs = p.Cbs
GROUP BY p.Cbs;

-- 1. resumo (CbsNaoConsecutivos mantido a 0 para a pagina)
SELECT (SELECT COUNT(*) FROM #cbs) AS CbsTotal,
       (SELECT COUNT(DISTINCT Cbs) FROM #s) AS CbsComSelos,
       (SELECT COUNT(*) FROM #cbs c WHERE NOT EXISTS (SELECT 1 FROM #s s WHERE s.Cbs = c.Cbs)) AS CbsSemSelos,
       (SELECT COUNT(*) FROM #bad) AS CbsComErro,
       0 AS CbsNaoConsecutivos,
       (SELECT COUNT(DISTINCT Cbs) FROM #prob WHERE Problema = N'Caráter especial') AS PorCaraterEspecial,
       (SELECT COUNT(DISTINCT Cbs) FROM #prob WHERE Problema = N'Menos de 16 dígitos') AS PorMenosDe16,
       (SELECT COUNT(DISTINCT Cbs) FROM #prob WHERE Problema = N'Mais de 16 dígitos') AS PorMaisDe16;

-- 2. lista (primeiras 300)
SELECT TOP 300 b.Cbs, b.NumSelos, b.Selo1, b.Selo2,
       (SELECT STRING_AGG(p.Problema, N'; ') FROM #prob p WHERE p.Cbs = b.Cbs) AS Problema,
       1 AS Grave
FROM #bad b
ORDER BY b.Cbs;
